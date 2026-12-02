//! Optional Luau debugger (feature `debug-runtime`).
//!
//! Keeps breakpoint/step/FFI out of [`crate::session`]. Attach is opt-in per plugin.

mod controller;
mod ffi;
pub(crate) mod invoke;
mod value;

#[cfg(test)]
mod tests;

pub use controller::{
    attach, clear_breakpoint, continue_execution, detach, is_attached, locals, set_breakpoint,
    stack, step_into, ContinueResult, DebugPauseInfo, StackFrameDto as StackFrame,
};
pub use value::LocalValue;

/// Register the main plugin chunk so line breakpoints can be placed on it.
pub fn register_main_chunk(plugin_id: &str, chunk: mlua::Function) {
    controller::register_main_chunk(plugin_id, chunk);
}

/// Drop debug state when a session stops.
pub fn on_session_stop(plugin_id: &str) {
    let _ = detach(plugin_id);
    controller::clear_main_chunk(plugin_id);
}

/// Serialize the last pause snapshot as JSON (if any).
pub fn controller_pause_json(plugin_id: &str) -> Option<String> {
    controller::peek_pause_info(plugin_id).and_then(|info| serde_json::to_string(&info).ok())
}
