//! Thin entrypoint invoke seam.
//!
//! Production always uses sync [`Function::call`]. When the optional
//! `debug-runtime` feature is enabled and a debugger is attached, execution is
//! delegated to [`crate::debug`].

use mlua::{Function, IntoLuaMulti, Lua, Value};

/// Result of invoking a plugin entrypoint.
#[derive(Debug)]
pub enum InvokeOutcome {
    /// Entrypoint finished; value is the Lua return.
    Done(Value),
    /// Debugger paused mid-execution (only with `debug-runtime` + attach).
    Paused,
}

/// Call `func` with `args`, using the debug resume path when attached.
pub fn invoke_function(
    lua: &Lua,
    plugin_id: &str,
    func: Function,
    args: impl IntoLuaMulti,
) -> Result<InvokeOutcome, String> {
    #[cfg(feature = "debug-runtime")]
    {
        if crate::debug::is_attached(plugin_id) {
            return crate::debug::invoke::resume_entrypoint(lua, plugin_id, func, args);
        }
    }
    let _ = plugin_id;
    let value = func
        .call(args)
        .map_err(|e| format!("entrypoint call failed: {e}"))?;
    Ok(InvokeOutcome::Done(value))
}
