//! Process-level diagnostics for escaped Luau C++ exceptions and soft errors.

use std::cell::RefCell;
use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int, c_void};
use std::sync::Once;

thread_local! {
    static CURRENT_PLUGIN_OP: RefCell<Option<CString>> = const { RefCell::new(None) };
}

extern "C" {
    fn fluau_install_terminate_hook();
    fn fluau_call_protected(
        fn_: Option<unsafe extern "C" fn(*mut c_void)>,
        data: *mut c_void,
        err_out: *mut c_char,
        err_cap: usize,
    ) -> c_int;
}

/// Called from the C++ terminate handler (must stay valid while terminate runs).
#[no_mangle]
pub unsafe extern "C" fn fluau_current_plugin_op() -> *const std::os::raw::c_char {
    CURRENT_PLUGIN_OP.with(|slot| match slot.borrow().as_ref() {
        Some(s) => s.as_ptr(),
        None => std::ptr::null(),
    })
}

/// Install the terminate hook once (safe to call repeatedly).
pub fn install_diagnostic_hooks() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| unsafe {
        fluau_install_terminate_hook();
    });
}

/// RAII scope that labels the current plugin operation for terminate diagnostics.
pub struct PluginOpGuard {
    prev: Option<CString>,
}

impl PluginOpGuard {
    pub fn enter(plugin_id: &str, op: &str) -> Self {
        let label = format!("[{plugin_id}] {op}");
        let c = CString::new(label).unwrap_or_else(|_| CString::new("fluau op").unwrap());
        let prev = CURRENT_PLUGIN_OP.with(|slot| slot.borrow_mut().replace(c));
        Self { prev }
    }
}

impl Drop for PluginOpGuard {
    fn drop(&mut self) {
        let prev = self.prev.take();
        CURRENT_PLUGIN_OP.with(|slot| {
            *slot.borrow_mut() = prev;
        });
    }
}

/// Format a plugin-scoped error, log it, and return the string for `Err(...)`.
///
/// Uses the error's `Display` form in the returned string (mlua includes Lua
/// traceback in `Display` for `CallbackError`). Also logs `Debug` on stderr
/// when it differs, for generic diagnostics — no special-casing of error kinds.
pub fn plugin_err(plugin_id: &str, op: &str, e: impl std::fmt::Display + std::fmt::Debug) -> String {
    let display = e.to_string();
    let msg = format!("[{plugin_id}] {op}: {display}");
    eprintln!("fluau: {msg}");
    let debug = format!("{e:?}");
    if debug != display {
        eprintln!("fluau: [{plugin_id}] {op} debug: {debug}");
    }
    msg
}

/// Run `f` inside a C++ try/catch so escaped `std::exception` (e.g. Luau
/// `lua_exception`) becomes `Err` instead of `std::terminate` when unwind
/// reaches this frame.
pub fn call_protected<R, F>(
    plugin_id: impl Into<String>,
    op: impl Into<String>,
    f: F,
) -> Result<R, String>
where
    F: FnOnce() -> Result<R, String>,
{
    install_diagnostic_hooks();
    let plugin_id = plugin_id.into();
    let op = op.into();

    let mut out: Option<Result<R, String>> = None;
    let mut f_slot: Option<F> = Some(f);

    struct Ctx<R, F> {
        f_slot: *mut Option<F>,
        out: *mut Option<Result<R, String>>,
    }

    unsafe extern "C" fn trampoline<R, F: FnOnce() -> Result<R, String>>(data: *mut c_void) {
        let ctx = &*(data as *const Ctx<R, F>);
        if let Some(f) = (*ctx.f_slot).take() {
            *ctx.out = Some(f());
        }
    }

    let mut ctx = Ctx {
        f_slot: &mut f_slot,
        out: &mut out,
    };
    let mut errbuf = vec![0 as c_char; 4096];
    let rc = unsafe {
        fluau_call_protected(
            Some(trampoline::<R, F>),
            &mut ctx as *mut Ctx<R, F> as *mut c_void,
            errbuf.as_mut_ptr(),
            errbuf.len(),
        )
    };

    if rc != 0 {
        let raw = unsafe { CStr::from_ptr(errbuf.as_ptr()) };
        let what = raw.to_string_lossy();
        return Err(plugin_err(
            &plugin_id,
            &op,
            format!("uncaught C++ exception: {what}"),
        ));
    }

    out.unwrap_or_else(|| {
        Err(plugin_err(
            &plugin_id,
            &op,
            "protected call produced no result",
        ))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plugin_err_includes_display() {
        let msg = plugin_err("hello", "render", "boom");
        assert!(msg.contains("[hello]"));
        assert!(msg.contains("render"));
        assert!(msg.contains("boom"));
    }

    #[test]
    fn plugin_err_includes_multiline_display() {
        let err = "runtime error: nope\nstack traceback:\n\tmain.lua:1";
        let msg = plugin_err("p", "render", err);
        assert!(msg.contains("stack traceback"));
        assert!(msg.contains("main.lua:1"));
    }
}
