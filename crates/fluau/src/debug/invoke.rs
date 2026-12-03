//! Debug-attached entrypoint runner (`Thread::resume`).

use mlua::{Function, IntoLuaMulti, Lua, MultiValue, ThreadStatus, Value};

use super::controller::{self, ContinueResult};
use crate::invoke::InvokeOutcome;

pub(crate) fn resume_entrypoint(
    lua: &Lua,
    plugin_id: &str,
    func: Function,
    args: impl IntoLuaMulti,
) -> Result<InvokeOutcome, String> {
    let thread = lua
        .create_thread(func)
        .map_err(|e| format!("create_thread: {e}"))?;

    // First resume with args.
    match thread.resume::<MultiValue>(args) {
        Ok(values) => match thread.status() {
            ThreadStatus::Finished => {
                let value = values.into_iter().next().unwrap_or(Value::Nil);
                Ok(InvokeOutcome::Done(value))
            }
            ThreadStatus::Resumable => {
                // Yielded at breakpoint/step.
                let _ = controller::on_entrypoint_yielded(plugin_id, thread)?;
                Ok(InvokeOutcome::Paused)
            }
            other => Err(format!("unexpected thread status after resume: {other:?}")),
        },
        Err(e) => {
            // If we still yielded (edge cases), treat as pause when snapshot exists.
            if thread.status() == ThreadStatus::Resumable {
                if controller::on_entrypoint_yielded(plugin_id, thread).is_ok() {
                    return Ok(InvokeOutcome::Paused);
                }
            }
            Err(format!("debug resume failed: {e}"))
        }
    }
}

/// Map a [`ContinueResult`] into an [`InvokeOutcome`] for callers that expect it.
#[allow(dead_code)]
pub(crate) fn continue_result_to_outcome(result: ContinueResult) -> InvokeOutcome {
    match result {
        ContinueResult::Finished { value, .. } => InvokeOutcome::Done(value),
        ContinueResult::Paused(_) => InvokeOutcome::Paused,
    }
}
