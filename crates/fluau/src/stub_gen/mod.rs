//! Parse `#[host_module]` traits, `HostType` / `HostUserData` types, and emit Luau stubs.

mod emit;
mod model;
mod parse;

use std::env;
use std::fs;
use std::path::{Path, PathBuf};

pub use emit::emit_luau;
pub use model::{
    HostApiModel, HostField, HostMethod, HostModule, HostTypeDef, HostUserDataDef, LuauType,
};
pub use parse::{parse_directory, parse_source, ParseError};

const DEFAULT_HOST_D_LUAU: &str = "assets/plugins/_types/host.d.luau";

/// Convenience: parse a host source tree and return Luau stub file contents.
pub fn generate_luau_stubs(host_src_dir: impl AsRef<std::path::Path>) -> Result<String, ParseError> {
    let mut model = parse_directory(host_src_dir)?;
    rewrite_userdata_names(&mut model);
    Ok(emit_luau(&model))
}

/// One-liner for app `build.rs`: scan HostAPI sources and write `host.d.luau`.
///
/// - Scans `{CARGO_MANIFEST_DIR}/src` recursively by default.
/// - Optional `fluau.yaml` (walked from the crate root upward):
///   - `stubs.host_d_luau` — output path relative to the yaml directory
///     (default `assets/plugins/_types/host.d.luau`)
///   - `rust.host_apis` — optional scan root relative to the crate
/// - Emits `cargo:rerun-if-changed` for `src` and the yaml file when found.
/// - Writes the stub only when contents change.
pub fn emit_host_stubs() {
    let manifest = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap_or_else(|_| ".".into()));
    println!("cargo:rerun-if-changed=src");

    let yaml_path = find_fluau_yaml(&manifest);
    if let Some(ref path) = yaml_path {
        println!("cargo:rerun-if-changed={}", path.display());
    }

    let (app_root, host_out_rel, scan_override) = match yaml_path.as_ref() {
        Some(path) => {
            let text = fs::read_to_string(path).unwrap_or_default();
            let root = path
                .parent()
                .map(Path::to_path_buf)
                .unwrap_or_else(|| manifest.clone());
            let out = yaml_key(&text, "host_d_luau")
                .unwrap_or_else(|| DEFAULT_HOST_D_LUAU.to_string());
            let scan = yaml_key(&text, "host_apis");
            (root, out, scan)
        }
        None => {
            let root = manifest
                .parent()
                .map(Path::to_path_buf)
                .unwrap_or_else(|| manifest.clone());
            (root, DEFAULT_HOST_D_LUAU.to_string(), None)
        }
    };

    let scan_root = match scan_override {
        Some(rel) => manifest.join(rel),
        None => manifest.join("src"),
    };

    let stubs = match generate_luau_stubs(&scan_root) {
        Ok(s) => s,
        Err(e) => {
            println!("cargo:warning=host stub generation failed: {e}");
            return;
        }
    };

    let out = app_root.join(host_out_rel);
    if let Some(parent) = out.parent() {
        let _ = fs::create_dir_all(parent);
    }

    let previous = fs::read_to_string(&out).unwrap_or_default();
    if previous == stubs {
        return;
    }
    if let Err(e) = fs::write(&out, &stubs) {
        println!("cargo:warning=failed to write {}: {e}", out.display());
    } else {
        println!("cargo:warning=updated {}", out.display());
    }
}

fn find_fluau_yaml(start: &Path) -> Option<PathBuf> {
    let mut dir = start.to_path_buf();
    loop {
        let candidate = dir.join("fluau.yaml");
        if candidate.is_file() {
            return Some(candidate);
        }
        if !dir.pop() {
            return None;
        }
    }
}

/// First unquoted scalar value for `key:` anywhere in a simple YAML document.
fn yaml_key(doc: &str, key: &str) -> Option<String> {
    let prefix = format!("{key}:");
    for line in doc.lines() {
        let trimmed = line.trim();
        let Some(rest) = trimmed.strip_prefix(&prefix) else {
            continue;
        };
        let mut val = rest.trim();
        if let Some((before, _)) = val.split_once('#') {
            val = before.trim();
        }
        val = val.trim_matches(|c| c == '"' || c == '\'');
        if !val.is_empty() {
            return Some(val.to_string());
        }
    }
    None
}

fn rewrite_userdata_names(model: &mut HostApiModel) {
    let renames: Vec<(String, String)> = model
        .userdata
        .iter()
        .filter(|u| u.name != u.rust_name)
        .map(|u| (u.rust_name.clone(), u.name.clone()))
        .collect();
    if renames.is_empty() {
        return;
    }
    for module in &mut model.modules {
        for method in &mut module.methods {
            for (_, ty) in &mut method.params {
                rename_luau_type(ty, &renames);
            }
            rename_luau_type(&mut method.ret, &renames);
        }
    }
    for ud in &mut model.userdata {
        for method in &mut ud.methods {
            for (_, ty) in &mut method.params {
                rename_luau_type(ty, &renames);
            }
            rename_luau_type(&mut method.ret, &renames);
        }
    }
}

fn rename_luau_type(ty: &mut LuauType, renames: &[(String, String)]) {
    match ty {
        LuauType::Named(n) => {
            if let Some((_, to)) = renames.iter().find(|(from, _)| from == n) {
                *n = to.clone();
            }
        }
        LuauType::Optional(inner) | LuauType::StringMap(inner) | LuauType::Array(inner) => {
            rename_luau_type(inner, renames);
        }
        LuauType::Table(fields) => {
            for (_, t) in fields {
                rename_luau_type(t, renames);
            }
        }
        _ => {}
    }
}
