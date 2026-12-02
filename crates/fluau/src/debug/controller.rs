//! Per-plugin debug attach state, breakpoints, and pause snapshots.

use mlua::{Function, Lua, Thread};
use serde_json::Value as JsonValue;
use std::collections::HashMap;
use std::sync::Mutex;

use super::ffi;
use super::value::LocalValue;

lazy_static::lazy_static! {
    static ref STATE: Mutex<HashMap<String, PluginDebug>> = Mutex::new(HashMap::new());
    static ref MAIN_CHUNKS: Mutex<HashMap<String, Function>> = Mutex::new(HashMap::new());
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PauseReason {
    Breakpoint,
    Step,
}

#[derive(Clone, Debug)]
pub struct LocalBinding {
    pub name: String,
    pub value: JsonValue,
}

#[derive(Clone, Debug)]
pub struct StackFrame {
    pub level: u32,
    pub name: String,
    pub source: String,
    pub what: String,
    pub line: i32,
    pub locals: Vec<LocalBinding>,
}

#[derive(Clone, Debug)]
pub struct PauseSnapshot {
    pub reason: PauseReason,
    pub frames: Vec<StackFrame>,
}

/// Host-facing pause info (JSON-serializable).
#[derive(Clone, Debug, serde::Serialize)]
pub struct DebugPauseInfo {
    pub reason: String,
    pub frames: Vec<StackFrameDto>,
}

#[derive(Clone, Debug, serde::Serialize)]
pub struct StackFrameDto {
    pub level: u32,
    pub name: String,
    pub source: String,
    pub what: String,
    pub line: i32,
    pub locals: Vec<LocalValue>,
}

struct PluginDebug {
    lua: Lua,
    attached: bool,
    /// Skip the next break callback (resume past re-hit breakpoint).
    skip_next_break: bool,
    /// Want single-step after continue.
    step_requested: bool,
    last_pause: Option<PauseSnapshot>,
    /// Yielded entrypoint thread waiting for continue/step.
    paused_thread: Option<Thread>,
    breakpoints: Vec<(String, i32)>,
}

pub fn register_main_chunk(plugin_id: &str, chunk: Function) {
    if let Ok(mut map) = MAIN_CHUNKS.lock() {
        map.insert(plugin_id.to_string(), chunk);
    }
}

pub fn clear_main_chunk(plugin_id: &str) {
    if let Ok(mut map) = MAIN_CHUNKS.lock() {
        map.remove(plugin_id);
    }
}

pub fn is_attached(plugin_id: &str) -> bool {
    STATE
        .lock()
        .ok()
        .and_then(|s| s.get(plugin_id).map(|d| d.attached))
        .unwrap_or(false)
}

pub fn attach(plugin_id: &str, lua: &Lua) -> Result<(), String> {
    ffi::register_vm(lua, plugin_id)?;
    let mut state = STATE.lock().map_err(|e| e.to_string())?;
    state.insert(
        plugin_id.to_string(),
        PluginDebug {
            lua: lua.clone(),
            attached: true,
            skip_next_break: false,
            step_requested: false,
            last_pause: None,
            paused_thread: None,
            breakpoints: Vec::new(),
        },
    );
    Ok(())
}

pub fn detach(plugin_id: &str) -> Result<(), String> {
    let mut state = STATE.lock().map_err(|e| e.to_string())?;
    if let Some(dbg) = state.remove(plugin_id) {
        ffi::unregister_vm(&dbg.lua);
        let _ = ffi::set_single_step(&dbg.lua, false);
    }
    Ok(())
}

pub fn set_breakpoint(plugin_id: &str, source: &str, line: i32) -> Result<i32, String> {
    let state = STATE.lock().map_err(|e| e.to_string())?;
    let dbg = state
        .get(plugin_id)
        .ok_or_else(|| format!("debugger not attached to '{plugin_id}'"))?;
    if !dbg.attached {
        return Err("debugger not attached".into());
    }
    let chunk = MAIN_CHUNKS
        .lock()
        .map_err(|e| e.to_string())?
        .get(plugin_id)
        .cloned()
        .ok_or_else(|| {
            format!("no main chunk registered for '{plugin_id}' (start session before breakpoints)")
        })?;
    let _ = source; // Luau BP is per-function; main chunk covers nested lines.
    let placed = ffi::function_breakpoint(&dbg.lua, &chunk, line, true)?
        .ok_or_else(|| format!("no executable code at line {line}"))?;
    drop(state);
    if let Ok(mut state) = STATE.lock() {
        if let Some(dbg) = state.get_mut(plugin_id) {
            dbg.breakpoints.push((source.to_string(), placed));
        }
    }
    Ok(placed)
}

pub fn clear_breakpoint(plugin_id: &str, source: &str, line: i32) -> Result<(), String> {
    let state = STATE.lock().map_err(|e| e.to_string())?;
    let dbg = state
        .get(plugin_id)
        .ok_or_else(|| format!("debugger not attached to '{plugin_id}'"))?;
    let chunk = MAIN_CHUNKS
        .lock()
        .map_err(|e| e.to_string())?
        .get(plugin_id)
        .cloned()
        .ok_or_else(|| format!("no main chunk for '{plugin_id}'"))?;
    let _ = source;
    let _ = ffi::function_breakpoint(&dbg.lua, &chunk, line, false)?;
    Ok(())
}

pub(crate) fn should_skip_break(plugin_id: &str) -> bool {
    let Ok(mut state) = STATE.lock() else {
        return false;
    };
    let Some(dbg) = state.get_mut(plugin_id) else {
        return false;
    };
    if dbg.skip_next_break {
        dbg.skip_next_break = false;
        true
    } else {
        false
    }
}

pub(crate) fn record_pause(plugin_id: &str, snapshot: PauseSnapshot) {
    if let Ok(mut state) = STATE.lock() {
        if let Some(dbg) = state.get_mut(plugin_id) {
            dbg.last_pause = Some(snapshot);
        }
    }
}

pub(crate) fn store_paused_thread(plugin_id: &str, thread: Thread) {
    if let Ok(mut state) = STATE.lock() {
        if let Some(dbg) = state.get_mut(plugin_id) {
            dbg.paused_thread = Some(thread);
        }
    }
}

pub(crate) fn take_pause_info(plugin_id: &str) -> Option<DebugPauseInfo> {
    peek_pause_info(plugin_id)
}

pub(crate) fn peek_pause_info(plugin_id: &str) -> Option<DebugPauseInfo> {
    let state = STATE.lock().ok()?;
    let dbg = state.get(plugin_id)?;
    let snap = dbg.last_pause.as_ref()?;
    Some(snapshot_to_info(snap))
}

fn snapshot_to_info(snap: &PauseSnapshot) -> DebugPauseInfo {
    DebugPauseInfo {
        reason: match snap.reason {
            PauseReason::Breakpoint => "breakpoint".into(),
            PauseReason::Step => "step".into(),
        },
        frames: snap
            .frames
            .iter()
            .map(|f| StackFrameDto {
                level: f.level,
                name: f.name.clone(),
                source: f.source.clone(),
                what: f.what.clone(),
                line: f.line,
                locals: f
                    .locals
                    .iter()
                    .map(|l| LocalValue {
                        name: l.name.clone(),
                        value: l.value.clone(),
                    })
                    .collect(),
            })
            .collect(),
    }
}

pub fn stack(plugin_id: &str) -> Result<Vec<StackFrameDto>, String> {
    let state = STATE.lock().map_err(|e| e.to_string())?;
    let dbg = state
        .get(plugin_id)
        .ok_or_else(|| format!("debugger not attached to '{plugin_id}'"))?;
    let snap = dbg
        .last_pause
        .as_ref()
        .ok_or_else(|| "not paused".to_string())?;
    Ok(snapshot_to_info(snap).frames)
}

pub fn locals(plugin_id: &str, frame: u32) -> Result<Vec<LocalValue>, String> {
    let frames = stack(plugin_id)?;
    let f = frames
        .into_iter()
        .find(|f| f.level == frame)
        .ok_or_else(|| format!("no frame at level {frame}"))?;
    Ok(f.locals)
}

pub fn continue_execution(plugin_id: &str) -> Result<ContinueResult, String> {
    resume_paused(plugin_id, false)
}

pub fn step_into(plugin_id: &str) -> Result<ContinueResult, String> {
    resume_paused(plugin_id, true)
}

#[derive(Debug)]
pub enum ContinueResult {
    Paused(DebugPauseInfo),
    Finished(mlua::Value),
}

fn resume_paused(plugin_id: &str, step: bool) -> Result<ContinueResult, String> {
    let (lua, thread) = {
        let mut state = STATE.lock().map_err(|e| e.to_string())?;
        let dbg = state
            .get_mut(plugin_id)
            .ok_or_else(|| format!("debugger not attached to '{plugin_id}'"))?;
        let thread = dbg
            .paused_thread
            .take()
            .ok_or_else(|| "not paused".to_string())?;
        dbg.skip_next_break = true; // step past current breakpoint line
        dbg.step_requested = step;
        (dbg.lua.clone(), thread)
    };

    if step {
        ffi::set_single_step(&lua, true)?;
    } else {
        ffi::set_single_step(&lua, false)?;
    }

    let resume_result = thread.resume::<mlua::MultiValue>(());
    match thread.status() {
        mlua::ThreadStatus::Finished => {
            let value = resume_result
                .map(|v| v.into_iter().next().unwrap_or(mlua::Value::Nil))
                .unwrap_or(mlua::Value::Nil);
            let mut state = STATE.lock().map_err(|e| e.to_string())?;
            if let Some(dbg) = state.get_mut(plugin_id) {
                dbg.last_pause = None;
                dbg.paused_thread = None;
            }
            let _ = ffi::set_single_step(&lua, false);
            Ok(ContinueResult::Finished(value))
        }
        mlua::ThreadStatus::Resumable => {
            let _ = resume_result;
            store_paused_thread(plugin_id, thread);
            let info = take_pause_info(plugin_id).unwrap_or(DebugPauseInfo {
                reason: if step {
                    "step".into()
                } else {
                    "breakpoint".into()
                },
                frames: vec![],
            });
            Ok(ContinueResult::Paused(info))
        }
        other => {
            let err = resume_result.err().map(|e| e.to_string()).unwrap_or_default();
            Err(format!("resume ended in status {other:?}: {err}"))
        }
    }
}

/// Called from invoke when resume yields: stash thread + return pause info.
pub(crate) fn on_entrypoint_yielded(
    plugin_id: &str,
    thread: Thread,
) -> Result<DebugPauseInfo, String> {
    store_paused_thread(plugin_id, thread);
    take_pause_info(plugin_id).ok_or_else(|| "paused without snapshot".into())
}
