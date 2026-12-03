//! Per-plugin debug attach state, breakpoints, and pause snapshots.

use mlua::{Function, Lua, Thread};
use serde_json::Value as JsonValue;
use std::collections::HashMap;
use std::sync::Mutex;

use super::ffi;
use super::value::LocalValue;

lazy_static::lazy_static! {
    static ref STATE: Mutex<HashMap<String, PluginDebug>> = Mutex::new(HashMap::new());
    /// plugin_id → (chunk source name like `@counter` / `@helpers` → Function)
    static ref CHUNKS: Mutex<HashMap<String, HashMap<String, Function>>> = Mutex::new(HashMap::new());
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PauseReason {
    Breakpoint,
    Step,
}

/// Which entrypoint parked the VM (affects continue finish handling).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum PauseKind {
    #[default]
    Event,
    Render,
}

#[derive(Clone, Debug)]
pub struct LocalBinding {
    pub name: String,
    pub value: JsonValue,
    /// `"local"` or `"upvalue"`.
    pub kind: String,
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

/// How the next singlestep resume should decide when to pause again.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum StepIntent {
    /// Pause on the next source line at any depth.
    Into,
    /// Pause on the next line at or above the depth where we started.
    Over { base_depth: i32 },
    /// Pause once stack depth drops below where we started.
    Out { base_depth: i32 },
}

struct PluginDebug {
    lua: Lua,
    attached: bool,
    /// Skip the next break callback (resume past re-hit breakpoint).
    skip_next_break: bool,
    /// Active step mode while singlestep is on (`None` = continue / not stepping).
    step_intent: Option<StepIntent>,
    /// While stepping into/over, ignore `debugstep` until `currentline` leaves this line.
    step_from_line: Option<i32>,
    last_pause: Option<PauseSnapshot>,
    /// Yielded entrypoint thread waiting for continue/step.
    paused_thread: Option<Thread>,
    breakpoints: Vec<(String, i32)>,
    /// Entrypoint that will park / is parked.
    pause_kind: PauseKind,
}

/// Register a compilable chunk for breakpoints (`source` is the Luau chunk name, e.g. `@counter`).
pub fn register_chunk(plugin_id: &str, source: &str, chunk: Function) {
    if let Ok(mut map) = CHUNKS.lock() {
        map.entry(plugin_id.to_string())
            .or_default()
            .insert(source.to_string(), chunk);
    }
}

/// Backward-compatible: register the plugin main chunk as `@<plugin_id>`.
pub fn register_main_chunk(plugin_id: &str, chunk: Function) {
    register_chunk(plugin_id, &format!("@{plugin_id}"), chunk);
}

pub fn clear_chunks(plugin_id: &str) {
    if let Ok(mut map) = CHUNKS.lock() {
        map.remove(plugin_id);
    }
}

fn resolve_chunk(plugin_id: &str, source: &str) -> Result<Function, String> {
    let map = CHUNKS.lock().map_err(|e| e.to_string())?;
    let plugin_chunks = map.get(plugin_id).ok_or_else(|| {
        format!("no chunks registered for '{plugin_id}' (start session before breakpoints)")
    })?;
    if let Some(f) = plugin_chunks.get(source) {
        return Ok(f.clone());
    }
    // Allow bare module names (`helpers`) as well as `@helpers`.
    let alt = if source.starts_with('@') {
        source[1..].to_string()
    } else {
        format!("@{source}")
    };
    if let Some(f) = plugin_chunks.get(&alt) {
        return Ok(f.clone());
    }
    // Empty / "main" → main chunk.
    if source.is_empty() || source == "main" {
        let main = format!("@{plugin_id}");
        if let Some(f) = plugin_chunks.get(&main) {
            return Ok(f.clone());
        }
    }
    Err(format!(
        "no chunk '{source}' for '{plugin_id}' (known: {})",
        plugin_chunks.keys().cloned().collect::<Vec<_>>().join(", ")
    ))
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
            step_intent: None,
            step_from_line: None,
            last_pause: None,
            paused_thread: None,
            breakpoints: Vec::new(),
            pause_kind: PauseKind::Event,
        },
    );
    Ok(())
}

/// Declare which entrypoint is about to run (or is parked).
pub fn set_pause_kind(plugin_id: &str, kind: PauseKind) {
    if let Ok(mut state) = STATE.lock() {
        if let Some(dbg) = state.get_mut(plugin_id) {
            dbg.pause_kind = kind;
        }
    }
}

pub fn pause_kind(plugin_id: &str) -> PauseKind {
    STATE
        .lock()
        .ok()
        .and_then(|s| s.get(plugin_id).map(|d| d.pause_kind))
        .unwrap_or(PauseKind::Event)
}

pub fn detach(plugin_id: &str) -> Result<(), String> {
    let mut state = STATE.lock().map_err(|e| e.to_string())?;
    if let Some(dbg) = state.remove(plugin_id) {
        if let Some(ref thread) = dbg.paused_thread {
            let _ = ffi::set_single_step_thread(&dbg.lua, thread, false);
        }
        ffi::unregister_vm(&dbg.lua);
    }
    super::notify::complete_waiter(
        plugin_id,
        Err("debugger detached while waiting for continue".into()),
    );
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
    let chunk = resolve_chunk(plugin_id, source)?;
    let placed = ffi::function_breakpoint(&dbg.lua, &chunk, line, true)?
        .ok_or_else(|| format!("no executable code at line {line} in {source}"))?;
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
    let chunk = resolve_chunk(plugin_id, source)?;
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

/// True when a step hook should keep running (same line, inside a callee, etc.).
pub(crate) fn should_ignore_step(plugin_id: &str, line: i32, depth: i32) -> bool {
    let Ok(state) = STATE.lock() else {
        return false;
    };
    let Some(dbg) = state.get(plugin_id) else {
        return false;
    };
    let Some(intent) = dbg.step_intent else {
        // Singlestep without an intent shouldn't happen; ignore stray hooks.
        return true;
    };
    match intent {
        StepIntent::Into => matches!(dbg.step_from_line, Some(from) if from == line),
        StepIntent::Over { base_depth } => {
            if depth > base_depth {
                // Inside a callee — keep running until we return.
                true
            } else if depth == base_depth {
                matches!(dbg.step_from_line, Some(from) if from == line)
            } else {
                // Returned past the frame — pause.
                false
            }
        }
        StepIntent::Out { base_depth } => {
            // Keep running until the current frame returns.
            depth >= base_depth
        }
    }
}

pub(crate) fn record_pause(plugin_id: &str, snapshot: PauseSnapshot) {
    if let Ok(mut state) = STATE.lock() {
        if let Some(dbg) = state.get_mut(plugin_id) {
            dbg.step_intent = None;
            dbg.step_from_line = None;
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
                        kind: l.kind.clone(),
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
    resume_paused(plugin_id, None)
}

pub fn step_into(plugin_id: &str) -> Result<ContinueResult, String> {
    resume_paused(plugin_id, Some(StepIntent::Into))
}

pub fn step_over(plugin_id: &str) -> Result<ContinueResult, String> {
    resume_paused(plugin_id, Some(StepIntent::Over { base_depth: 0 }))
}

pub fn step_out(plugin_id: &str) -> Result<ContinueResult, String> {
    resume_paused(plugin_id, Some(StepIntent::Out { base_depth: 0 }))
}

#[derive(Debug)]
pub enum ContinueResult {
    Paused(DebugPauseInfo),
    Finished {
        value: mlua::Value,
        kind: PauseKind,
    },
}

fn resume_paused(
    plugin_id: &str,
    intent: Option<StepIntent>,
) -> Result<ContinueResult, String> {
    let (lua, thread, kind, stepping) = {
        let mut state = STATE.lock().map_err(|e| e.to_string())?;
        let dbg = state
            .get_mut(plugin_id)
            .ok_or_else(|| format!("debugger not attached to '{plugin_id}'"))?;
        let thread = dbg
            .paused_thread
            .take()
            .ok_or_else(|| "not paused".to_string())?;
        let last_reason = dbg.last_pause.as_ref().map(|s| s.reason);
        let last_line = dbg
            .last_pause
            .as_ref()
            .and_then(|s| s.frames.first().map(|f| f.line));
        let last_depth = dbg
            .last_pause
            .as_ref()
            .map(|s| s.frames.len() as i32)
            .unwrap_or(1);
        // Only skip a re-hit of LOP_BREAK when leaving a breakpoint pause.
        dbg.skip_next_break = matches!(last_reason, Some(PauseReason::Breakpoint));
        let resolved = intent.map(|i| match i {
            StepIntent::Into => StepIntent::Into,
            StepIntent::Over { .. } => StepIntent::Over {
                base_depth: last_depth,
            },
            StepIntent::Out { .. } => StepIntent::Out {
                base_depth: last_depth,
            },
        });
        dbg.step_intent = resolved;
        dbg.step_from_line = match resolved {
            Some(StepIntent::Into | StepIntent::Over { .. }) => last_line,
            _ => None,
        };
        (dbg.lua.clone(), thread, dbg.pause_kind, resolved.is_some())
    };

    // Must target the coroutine Thread — Luau singlestep is per-lua_State.
    ffi::set_single_step_thread(&lua, &thread, stepping)?;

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
                dbg.step_intent = None;
                dbg.step_from_line = None;
                dbg.pause_kind = PauseKind::Event;
            }
            let _ = ffi::set_single_step_thread(&lua, &thread, false);
            Ok(ContinueResult::Finished { value, kind })
        }
        mlua::ThreadStatus::Resumable => {
            let _ = resume_result;
            store_paused_thread(plugin_id, thread);
            let info = take_pause_info(plugin_id).unwrap_or(DebugPauseInfo {
                reason: if stepping {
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
    let info = take_pause_info(plugin_id)
        .ok_or_else(|| "paused without snapshot".to_string())?;
    if let Ok(json) = serde_json::to_string(&info) {
        super::notify::notify_pause(plugin_id, &json);
    }
    Ok(info)
}
