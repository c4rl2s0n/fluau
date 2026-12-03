//! Optional Luau debugger (feature `debug-runtime`).
//!
//! Keeps breakpoint/step/FFI out of [`crate::session`]. Attach is opt-in per plugin.

mod controller;
mod ffi;
pub(crate) mod invoke;
mod notify;
mod value;

#[cfg(test)]
mod tests;

pub use controller::{
    attach, clear_breakpoint, continue_execution, detach, is_attached, locals, pause_kind,
    set_breakpoint, set_pause_kind, stack, step_into, step_out, step_over, ContinueResult,
    DebugPauseInfo, PauseKind, StackFrameDto as StackFrame,
};
pub use notify::{
    cancel_waiter, complete_waiter, has_waiter, notify_pause, prepare_waiter, set_pause_listener,
};
pub use value::LocalValue;

/// Register the main plugin chunk so line breakpoints can be placed on it.
pub fn register_main_chunk(plugin_id: &str, chunk: mlua::Function) {
    controller::register_main_chunk(plugin_id, chunk);
}

/// Register any named chunk (`@pluginId` or `@moduleName`) for breakpoints.
pub fn register_chunk(plugin_id: &str, source: &str, chunk: mlua::Function) {
    controller::register_chunk(plugin_id, source, chunk);
}

/// Drop debug state when a session stops.
pub fn on_session_stop(plugin_id: &str) {
    let _ = detach(plugin_id);
    controller::clear_chunks(plugin_id);
    notify::cancel_waiter(plugin_id);
}

/// Serialize the last pause snapshot as JSON (if any).
pub fn controller_pause_json(plugin_id: &str) -> Option<String> {
    controller::peek_pause_info(plugin_id).and_then(|info| serde_json::to_string(&info).ok())
}
