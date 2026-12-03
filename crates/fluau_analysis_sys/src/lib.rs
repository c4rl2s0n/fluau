//! Safe Rust wrapper around the Luau.Analysis C ABI.
//!
//! Luau pin: tag **0.709** (see `vendor/VERSION.txt`). Sessions are
//! single-threaded; synchronize externally if shared across threads.

use std::ffi::{c_char, CStr};
use std::marker::PhantomData;
use std::ptr;

mod ffi {
    use std::ffi::c_char;
    use std::os::raw::c_int;

    #[repr(C)]
    pub struct FluauAnalysisSession {
        _private: [u8; 0],
    }

    extern "C" {
        pub fn fluau_analysis_create() -> *mut FluauAnalysisSession;
        pub fn fluau_analysis_destroy(session: *mut FluauAnalysisSession);
        pub fn fluau_analysis_load_definition(
            session: *mut FluauAnalysisSession,
            name: *const c_char,
            name_len: usize,
            source: *const c_char,
            source_len: usize,
            err_out: *mut *mut c_char,
            err_len: *mut usize,
        ) -> c_int;
        pub fn fluau_analysis_update_document(
            session: *mut FluauAnalysisSession,
            uri: *const c_char,
            uri_len: usize,
            source: *const c_char,
            source_len: usize,
            err_out: *mut *mut c_char,
            err_len: *mut usize,
        ) -> c_int;
        pub fn fluau_analysis_remove_document(
            session: *mut FluauAnalysisSession,
            uri: *const c_char,
            uri_len: usize,
        ) -> c_int;
        pub fn fluau_analysis_check(
            session: *mut FluauAnalysisSession,
            uri: *const c_char,
            uri_len: usize,
            json_out: *mut *mut c_char,
            json_len: *mut usize,
        ) -> c_int;
        pub fn fluau_analysis_autocomplete(
            session: *mut FluauAnalysisSession,
            uri: *const c_char,
            uri_len: usize,
            line: u32,
            character: u32,
            json_out: *mut *mut c_char,
            json_len: *mut usize,
        ) -> c_int;
        pub fn fluau_analysis_hover(
            session: *mut FluauAnalysisSession,
            uri: *const c_char,
            uri_len: usize,
            line: u32,
            character: u32,
            json_out: *mut *mut c_char,
            json_len: *mut usize,
        ) -> c_int;
        pub fn fluau_analysis_free(buffer: *mut c_char);
    }
}

/// Opaque Analysis frontend session (in-memory modules + global defs only).
pub struct AnalysisSession {
    raw: *mut ffi::FluauAnalysisSession,
    _not_sync: PhantomData<*mut ()>,
}

unsafe impl Send for AnalysisSession {}

impl AnalysisSession {
    pub fn new() -> Result<Self, String> {
        let raw = unsafe { ffi::fluau_analysis_create() };
        if raw.is_null() {
            return Err("fluau_analysis_create failed".into());
        }
        Ok(Self {
            raw,
            _not_sync: PhantomData,
        })
    }

    pub fn load_definition(&mut self, name: &str, source: &str) -> Result<(), String> {
        if source.len() > 2 * 1024 * 1024 {
            return Err("definition too large".into());
        }
        let mut err: *mut c_char = ptr::null_mut();
        let mut err_len = 0usize;
        let rc = unsafe {
            ffi::fluau_analysis_load_definition(
                self.raw,
                name.as_ptr().cast(),
                name.len(),
                source.as_ptr().cast(),
                source.len(),
                &mut err,
                &mut err_len,
            )
        };
        take_err(rc, err, "load_definition")
    }

    pub fn update_document(&mut self, uri: &str, source: &str) -> Result<(), String> {
        if source.len() > 2 * 1024 * 1024 {
            return Err("document too large".into());
        }
        let mut err: *mut c_char = ptr::null_mut();
        let mut err_len = 0usize;
        let rc = unsafe {
            ffi::fluau_analysis_update_document(
                self.raw,
                uri.as_ptr().cast(),
                uri.len(),
                source.as_ptr().cast(),
                source.len(),
                &mut err,
                &mut err_len,
            )
        };
        take_err(rc, err, "update_document")
    }

    pub fn remove_document(&mut self, uri: &str) -> Result<(), String> {
        let rc = unsafe {
            ffi::fluau_analysis_remove_document(self.raw, uri.as_ptr().cast(), uri.len())
        };
        if rc == 0 {
            Ok(())
        } else {
            Err(format!("remove_document failed ({rc})"))
        }
    }

    /// JSON array of LSP-shaped diagnostics.
    pub fn check(&mut self, uri: &str) -> Result<String, String> {
        take_json(|json_out, json_len| unsafe {
            ffi::fluau_analysis_check(
                self.raw,
                uri.as_ptr().cast(),
                uri.len(),
                json_out,
                json_len,
            )
        })
    }

    pub fn autocomplete(&mut self, uri: &str, line: u32, character: u32) -> Result<String, String> {
        take_json(|json_out, json_len| unsafe {
            ffi::fluau_analysis_autocomplete(
                self.raw,
                uri.as_ptr().cast(),
                uri.len(),
                line,
                character,
                json_out,
                json_len,
            )
        })
    }

    pub fn hover(&mut self, uri: &str, line: u32, character: u32) -> Result<String, String> {
        take_json(|json_out, json_len| unsafe {
            ffi::fluau_analysis_hover(
                self.raw,
                uri.as_ptr().cast(),
                uri.len(),
                line,
                character,
                json_out,
                json_len,
            )
        })
    }
}

impl Drop for AnalysisSession {
    fn drop(&mut self) {
        if !self.raw.is_null() {
            unsafe { ffi::fluau_analysis_destroy(self.raw) };
            self.raw = ptr::null_mut();
        }
    }
}

fn take_err(rc: i32, err: *mut c_char, what: &str) -> Result<(), String> {
    let msg = steal_cstr(err);
    if rc == 0 {
        Ok(())
    } else {
        Err(msg.unwrap_or_else(|| format!("{what} failed ({rc})")))
    }
}

fn take_json(f: impl FnOnce(*mut *mut c_char, *mut usize) -> i32) -> Result<String, String> {
    let mut json: *mut c_char = ptr::null_mut();
    let mut len = 0usize;
    let rc = f(&mut json, &mut len);
    let body = steal_cstr(json);
    if rc == 0 {
        Ok(body.unwrap_or_else(|| "[]".into()))
    } else if let Some(b) = body {
        // Exception path may still return diagnostic JSON.
        if b.starts_with('[') || b.starts_with('{') {
            Ok(b)
        } else {
            Err(format!("analysis call failed ({rc}): {b}"))
        }
    } else {
        Err(format!("analysis call failed ({rc})"))
    }
}

fn steal_cstr(p: *mut c_char) -> Option<String> {
    if p.is_null() {
        return None;
    }
    let s = unsafe { CStr::from_ptr(p) }
        .to_string_lossy()
        .into_owned();
    unsafe { ffi::fluau_analysis_free(p) };
    Some(s)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unknown_global_is_reported_then_cleared_by_definition() {
        let mut s = AnalysisSession::new().expect("create");
        let uri = "file:///plugin.luau";
        s.update_document(uri, "local x = host.ping()\nreturn x\n")
            .unwrap();
        let before = s.check(uri).unwrap();
        assert!(
            before.contains("host") || before.contains("Unknown"),
            "expected unknown global diagnostic, got {before}"
        );

        s.load_definition(
            "host",
            "declare host: { ping: () -> string }\n",
        )
        .unwrap();
        s.update_document(uri, "local x = host.ping()\nreturn x\n")
            .unwrap();
        let after = s.check(uri).unwrap();
        assert_eq!(after, "[]", "expected clean check after defs, got {after}");
    }

    #[test]
    fn rejects_oversized_document() {
        let mut s = AnalysisSession::new().expect("create");
        let big = "a".repeat(2 * 1024 * 1024 + 1);
        let err = s.update_document("file:///x.luau", &big).unwrap_err();
        assert!(err.contains("too large"));
    }

    #[test]
    fn rejects_oversized_definition() {
        let mut s = AnalysisSession::new().expect("create");
        let big = "a".repeat(2 * 1024 * 1024 + 1);
        let err = s.load_definition("host", &big).unwrap_err();
        assert!(err.contains("too large"));
    }

    #[test]
    fn hostile_uri_keys_do_not_open_filesystem() {
        let mut s = AnalysisSession::new().expect("create");
        let overlong = "u".repeat(4096);
        for uri in ["../outside.luau", "file:///etc/passwd", overlong.as_str()] {
            s.update_document(uri, "local x = 1\n").expect("update");
            let diags = s.check(uri).expect("check");
            assert!(diags.starts_with('['), "expected JSON array for {uri}: {diags}");
            s.remove_document(uri).expect("remove");
        }
    }

    #[test]
    fn extreme_positions_do_not_abort() {
        let mut s = AnalysisSession::new().expect("create");
        let uri = "file:///plugin.luau";
        s.update_document(uri, "local x = 1\n").unwrap();
        let ac = s.autocomplete(uri, u32::MAX, u32::MAX).expect("autocomplete");
        assert!(ac.starts_with('['), "expected JSON array: {ac}");
        let hover = s.hover(uri, u32::MAX, u32::MAX).expect("hover");
        assert!(
            hover.starts_with('{') || hover == "{}",
            "expected JSON object: {hover}"
        );
    }

    #[test]
    fn autocomplete_member_after_dot() {
        let mut s = AnalysisSession::new().expect("create");
        s.load_definition("host", "declare host: { ping: () -> string }\n")
            .unwrap();
        let uri = "file:///plugin.luau";
        let src = "local x = host.\n";
        s.update_document(uri, src).unwrap();
        // Cursor after the trailing '.'
        let col = src.trim_end().len() as u32; // position after last char on line 0
        let items = s.autocomplete(uri, 0, col).unwrap();
        assert!(items.contains("ping"), "expected ping in {items}");
    }

    #[test]
    fn autocomplete_table_key_after_brace() {
        let mut s = AnalysisSession::new().expect("create");
        s.load_definition(
            "ui",
            r#"
export type ColumnProps = {
  spacing: number?,
  children: any,
}
declare ui: {
  Column: (props: ColumnProps) -> any,
}
"#,
        )
        .unwrap();
        let uri = "file:///plugin.luau";
        let src = "local w = ui.Column {\n";
        s.update_document(uri, src).unwrap();
        // Cursor after the trailing '{'
        let col = src.trim_end().len() as u32;
        let items = s.autocomplete(uri, 0, col).unwrap();
        assert!(
            items.contains("spacing"),
            "expected spacing table key in {items}"
        );
        assert!(
            !items.contains("\"label\":\"if\"") && !items.contains("\"label\":\"print\""),
            "property context must not include expression junk, got {items}"
        );
    }

    #[test]
    fn autocomplete_string_callable_table_key() {
        let mut s = AnalysisSession::new().expect("create");
        s.load_definition(
            "strings",
            r#"
declare strings: {
  countLabel: (args: { count: number }) -> string,
}
"#,
        )
        .unwrap();
        let uri = "file:///plugin.luau";
        let src = "local s = strings.countLabel({\n";
        s.update_document(uri, src).unwrap();
        let col = src.trim_end().len() as u32;
        let items = s.autocomplete(uri, 0, col).unwrap();
        assert!(items.contains("count"), "expected count in {items}");
        assert!(
            !items.contains("\"label\":\"if\"") && !items.contains("\"label\":\"print\""),
            "property context must not include expression junk, got {items}"
        );
    }

    #[test]
    fn loads_example_ui_d_luau() {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../example/assets/plugins/_types/ui.d.luau"
        );
        let src = std::fs::read_to_string(path).expect("ui.d.luau");
        let mut s = AnalysisSession::new().unwrap();
        s.load_definition("ui", &src).expect("load ui defs");
    }
}
