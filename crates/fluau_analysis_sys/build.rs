//! Build a **private** Luau 0.709 stack (Ast/Common/Config/Compiler/VM + Analysis)
//! plus the C ABI shim, then localize all symbols except `fluau_analysis_*` so this
//! crate can link beside mlua’s older Luau without duplicate-symbol errors.

use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

fn main() {
    let manifest = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let out_dir = PathBuf::from(env::var("OUT_DIR").unwrap());
    let vendor = manifest.join("vendor");
    let analysis_src = vendor.join("Analysis/src");
    let analysis_inc = vendor.join("Analysis/include");
    let shim_dir = manifest.join("shim");
    let build_dir = out_dir.join("cxx-build");
    let _ = fs::create_dir_all(&build_dir);

    println!("cargo:rerun-if-changed=shim");
    println!("cargo:rerun-if-changed=vendor/VERSION.txt");
    println!("cargo:rerun-if-changed=build.rs");

    let luau0 = luau0_src_root();
    let target = env::var("TARGET").unwrap_or_default();
    let host = env::var("HOST").unwrap_or_default();

    let mut cfg = cc::Build::new();
    cfg.cpp(true)
        .std("c++17")
        .warnings(false)
        .cargo_metadata(false)
        .out_dir(&build_dir)
        .define("LUA_API", "extern \"C\"")
        .define("LUACODE_API", "extern \"C\"")
        .define("LUAI_MAXCSTACK", "1000000")
        .define("LUA_VECTOR_SIZE", "3")
        .include(&analysis_inc)
        .include(luau0.join("luau/Ast/include"))
        .include(luau0.join("luau/Common/include"))
        .include(luau0.join("luau/Config/include"))
        .include(luau0.join("luau/Compiler/include"))
        .include(luau0.join("luau/VM/include"))
        .include(luau0.join("luau/VM/src"));

    cfg.flag_if_supported("-fvisibility=hidden");
    if target.contains("msvc") {
        cfg.define("FLUAU_ANALYSIS_API", "extern \"C\"");
    } else {
        cfg.define(
            "FLUAU_ANALYSIS_API",
            "extern \"C\" __attribute__((visibility(\"default\")))",
        );
    }

    if cfg!(debug_assertions) {
        cfg.define("LUAU_ENABLE_ASSERT", None);
    } else {
        cfg.flag_if_supported("-fno-math-errno");
    }

    add_sorted_cpp(&mut cfg, &luau0.join("luau/Ast/src"));
    add_sorted_cpp(&mut cfg, &luau0.join("luau/Common/src"));
    add_sorted_cpp(&mut cfg, &luau0.join("luau/Config/src"));
    add_sorted_cpp(&mut cfg, &luau0.join("luau/Compiler/src"));
    add_sorted_cpp(&mut cfg, &luau0.join("luau/VM/src"));
    let custom = luau0.join("luau/Custom/src");
    if custom.is_dir() {
        add_sorted_cpp(&mut cfg, &custom);
    }
    add_sorted_cpp(&mut cfg, &analysis_src);
    cfg.file(shim_dir.join("fluau_analysis.cpp"));
    println!("cargo:rerun-if-changed=shim/fluau_analysis.cpp");
    println!("cargo:rerun-if-changed=shim/fluau_analysis.h");

    cfg.compile("fluau_luau_analysis_raw");

    let raw_lib = build_dir.join("libfluau_luau_analysis_raw.a");
    let raw_lib = if raw_lib.exists() {
        raw_lib
    } else {
        // Some cc versions place the archive in OUT_DIR.
        out_dir.join("libfluau_luau_analysis_raw.a")
    };
    assert!(
        raw_lib.exists(),
        "expected raw archive at {} or OUT_DIR",
        build_dir.join("libfluau_luau_analysis_raw.a").display()
    );

    let extract_dir = out_dir.join("extract");
    let _ = fs::remove_dir_all(&extract_dir);
    fs::create_dir_all(&extract_dir).unwrap();
    run(
        Command::new("ar")
            .arg("x")
            .arg(&raw_lib)
            .current_dir(&extract_dir),
        "ar x",
    );

    let mut objs: Vec<PathBuf> = fs::read_dir(&extract_dir)
        .unwrap()
        .filter_map(|e| e.ok())
        .map(|e| e.path())
        .filter(|p| {
            p.extension()
                .and_then(|x| x.to_str())
                .map(|e| e == "o" || e == "obj")
                .unwrap_or(false)
        })
        .collect();
    objs.sort();
    assert!(!objs.is_empty(), "no objects extracted from {}", raw_lib.display());

    let bundle = out_dir.join("fluau_analysis_bundle.o");
    let mut ld = Command::new(env::var("LD").unwrap_or_else(|_| "ld".into()));
    ld.arg("-r").arg("-o").arg(&bundle);
    for o in &objs {
        ld.arg(o);
    }
    run(&mut ld, "ld -r bundle");

    let localized = out_dir.join("fluau_analysis_localized.o");
    localize_globals(&bundle, &localized);

    let lib_path = out_dir.join("libfluau_luau_analysis.a");
    let _ = fs::remove_file(&lib_path);
    run(
        Command::new("ar")
            .arg("crs")
            .arg(&lib_path)
            .arg(&localized),
        "ar",
    );

    println!("cargo:rustc-link-search=native={}", out_dir.display());
    println!("cargo:rustc-link-lib=static=fluau_luau_analysis");
    if let Some(stdlib) = cpp_stdlib(&target, &host) {
        println!("cargo:rustc-link-lib={stdlib}");
    }
}

fn luau0_src_root() -> PathBuf {
    let home = env::var("CARGO_HOME").unwrap_or_else(|_| {
        let home = env::var("HOME").unwrap_or_else(|_| "/tmp".into());
        format!("{home}/.cargo")
    });
    let registry = PathBuf::from(&home).join("registry/src");
    if let Ok(entries) = fs::read_dir(&registry) {
        for entry in entries.flatten() {
            let path = entry.path().join("luau0-src-0.18.3+luau709");
            if path.is_dir() {
                return path;
            }
        }
    }
    let manifest = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let local = manifest.join("vendor/luau0-src");
    if local.is_dir() {
        return local;
    }
    panic!(
        "could not locate luau0-src-0.18.3+luau709 under {registry:?}; \
         vendor it at crates/fluau_analysis_sys/vendor/luau0-src"
    );
}

fn add_sorted_cpp(cfg: &mut cc::Build, dir: &Path) {
    let mut sources: Vec<PathBuf> = fs::read_dir(dir)
        .unwrap_or_else(|e| panic!("missing {}: {e}", dir.display()))
        .filter_map(|e| e.ok())
        .map(|e| e.path())
        .filter(|p| p.extension().and_then(|x| x.to_str()) == Some("cpp"))
        .collect();
    sources.sort();
    for src in sources {
        println!("cargo:rerun-if-changed={}", src.display());
        cfg.file(src);
    }
}

fn localize_globals(input: &Path, output: &Path) {
    let exports = [
        "fluau_analysis_create",
        "fluau_analysis_destroy",
        "fluau_analysis_load_definition",
        "fluau_analysis_update_document",
        "fluau_analysis_remove_document",
        "fluau_analysis_check",
        "fluau_analysis_autocomplete",
        "fluau_analysis_hover",
        "fluau_analysis_free",
    ];
    for tool in ["llvm-objcopy", "objcopy"] {
        let mut cmd = Command::new(tool);
        cmd.arg(input).arg(output);
        for e in exports {
            cmd.arg(format!("--keep-global-symbol={e}"));
        }
        if run_ok(&mut cmd) {
            return;
        }
    }
    fs::copy(input, output).expect("copy bundle");
    println!(
        "cargo:warning=objcopy not found; Analysis Luau symbols not localized — \
         linking beside mlua may fail with duplicate symbols"
    );
}

fn run(cmd: &mut Command, what: &str) {
    let status = cmd.status().unwrap_or_else(|e| panic!("{what}: {e}"));
    if !status.success() {
        panic!("{what} failed: {status}");
    }
}

fn run_ok(cmd: &mut Command) -> bool {
    cmd.status().map(|s| s.success()).unwrap_or(false)
}

fn cpp_stdlib(target: &str, host: &str) -> Option<String> {
    let kind = if host == target { "HOST" } else { "TARGET" };
    if let Ok(v) = env::var(format!("CXXSTDLIB_{target}"))
        .or_else(|_| env::var(format!("CXXSTDLIB_{}", target.replace('-', "_"))))
        .or_else(|_| env::var(format!("{kind}_CXXSTDLIB")))
        .or_else(|_| env::var("CXXSTDLIB"))
    {
        return Some(v);
    }
    if target.contains("msvc") {
        None
    } else if target.contains("apple") || target.contains("freebsd") || target.contains("openbsd")
    {
        Some("c++".into())
    } else if target.contains("android") {
        Some("c++_shared".into())
    } else {
        Some("stdc++".into())
    }
}
