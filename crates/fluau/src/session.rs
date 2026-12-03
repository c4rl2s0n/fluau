//! Persistent Luau plugin sessions (sandboxed).
//!
//! Each plugin id owns one long-lived Lua VM. UI is produced by `render()`,
//! interactions arrive as JSON events via `on_event`. Host intents (`db` /
//! `http` / `app.provideResult`) are drained on the Rust host layer.

use crate::diagnostic::{self, call_protected, plugin_err, PluginOpGuard};
use crate::host::{self, api_registry, IntentOutcome, PermissionGate};
use crate::json_util::{
    json_to_lua, value_to_capability_json, value_to_intents_json, value_to_widget_json,
};
use crate::registry::{self, PluginGrants, PluginPermissions};
use crate::ui;
use lazy_static::lazy_static;
use mlua::{Function, Lua, Value};
use serde_json::Value as JsonValue;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

lazy_static! {
    static ref SESSIONS: Mutex<HashMap<String, Lua>> = Mutex::new(HashMap::new());
    /// Per-session prepare hooks (usually populated from [`HostApiEntry`] via [`crate::setup`]).
    static ref SESSION_PREPARE: Mutex<Vec<SessionPrepareFn>> = Mutex::new(Vec::new());
    static ref SESSION_CLEANUP: Mutex<Vec<SessionCleanupFn>> = Mutex::new(Vec::new());
}

pub use host::{SessionCleanupFn, SessionPrepareFn};

/// Clear all session prepare/cleanup hooks (called from [`crate::setup`]).
pub fn clear_session_hooks() {
    if let Ok(mut slot) = SESSION_PREPARE.lock() {
        slot.clear();
    }
    if let Ok(mut slot) = SESSION_CLEANUP.lock() {
        slot.clear();
    }
}

/// Append a prepare hook (order preserved; run after grants bind).
pub fn push_session_prepare(f: SessionPrepareFn) -> Result<(), String> {
    let mut slot = SESSION_PREPARE.lock().map_err(|e| e.to_string())?;
    slot.push(f);
    Ok(())
}

/// Append a cleanup hook (order preserved; run on session stop).
pub fn push_session_cleanup(f: SessionCleanupFn) -> Result<(), String> {
    let mut slot = SESSION_CLEANUP.lock().map_err(|e| e.to_string())?;
    slot.push(f);
    Ok(())
}

/// Replace prepare hooks with a single function (non-API / legacy use).
pub fn set_session_prepare(f: SessionPrepareFn) -> Result<(), String> {
    let mut slot = SESSION_PREPARE.lock().map_err(|e| e.to_string())?;
    *slot = vec![f];
    Ok(())
}

/// Replace cleanup hooks with a single function (non-API / legacy use).
pub fn set_session_cleanup(f: SessionCleanupFn) -> Result<(), String> {
    let mut slot = SESSION_CLEANUP.lock().map_err(|e| e.to_string())?;
    *slot = vec![f];
    Ok(())
}

/// Result of running a plugin entrypoint that may request host work.
#[derive(Clone, Debug)]
pub struct PluginResponse {
    pub widget_json: String,
    /// Values from `app.provideResult` intents collected while draining.
    pub provide_results: Vec<String>,
    /// When set, a debugger paused mid-round (JSON object). Resume via debug APIs.
    pub debug_pause_json: Option<String>,
}

/// Create (or replace) a plugin session with explicit permissions and grants.
pub fn start_plugin_with_modules(
    plugin_id: &str,
    script: &str,
    modules: HashMap<String, String>,
    permissions: PluginPermissions,
    grants: PluginGrants,
) -> Result<(), String> {
    start_plugin_with_modules_locale(
        plugin_id,
        script,
        modules,
        permissions,
        grants,
        None,
        None,
    )
}

/// Like [`start_plugin_with_modules`], with optional ARB locale + strings bundle.
pub fn start_plugin_with_modules_locale(
    plugin_id: &str,
    script: &str,
    modules: HashMap<String, String>,
    permissions: PluginPermissions,
    grants: PluginGrants,
    locale: Option<String>,
    strings: Option<crate::strings::PluginStringBundle>,
) -> Result<(), String> {
    let plugin_id_owned = plugin_id.to_string();
    let script = script.to_string();
    call_protected(plugin_id_owned.clone(), "start", move || {
        let plugin_id = plugin_id_owned;
        let _op = PluginOpGuard::enter(&plugin_id, "start");

        let session_grants = registry::resolve_session_grants(&permissions, &grants)
            .map_err(|e| plugin_err(&plugin_id, "start", e))?;

        PermissionGate::clear(&plugin_id);
        PermissionGate::bind(&plugin_id, session_grants.clone())
            .map_err(|e| plugin_err(&plugin_id, "start", e))?;

        if let Ok(slot) = SESSION_PREPARE.lock() {
            for prepare in slot.iter() {
                prepare(&plugin_id, &session_grants)
                    .map_err(|e| plugin_err(&plugin_id, "session_prepare", e))?;
            }
        }

        let granted_apis: Vec<String> = session_grants.host.keys().cloned().collect();

        let lua = Lua::new();
        ui::install_ui(&lua).map_err(|e| plugin_err(&plugin_id, "install_ui", e))?;
        inject_require(&lua, &plugin_id, modules)
            .map_err(|e| plugin_err(&plugin_id, "inject_require", e))?;
        let host = host::Host::new(&plugin_id);
        api_registry::inject_granted(&lua, host, &granted_apis)
            .map_err(|e| plugin_err(&plugin_id, "inject_host_apis", e))?;
        crate::strings::inject_strings(&lua, strings.as_ref(), locale.as_deref())
            .map_err(|e| plugin_err(&plugin_id, "inject_strings", e))?;

        // Luau sandbox: libs/globals read-only; local env for script writes.
        lua.sandbox(true)
            .map_err(|e| plugin_err(&plugin_id, "sandbox", e))?;

        #[cfg(feature = "debug-runtime")]
        let chunk = {
            let compiler = mlua::Compiler::new()
                .set_optimization_level(0)
                .set_debug_level(2);
            lua.load(&script)
                .set_name(&format!("@{plugin_id}"))
                .set_compiler(compiler)
                .into_function()
                .map_err(|e| plugin_err(&plugin_id, "load_script", e))?
        };
        #[cfg(not(feature = "debug-runtime"))]
        let chunk = lua
            .load(&script)
            .set_name(&format!("@{plugin_id}"))
            .into_function()
            .map_err(|e| plugin_err(&plugin_id, "load_script", e))?;
        #[cfg(feature = "debug-runtime")]
        crate::debug::register_main_chunk(&plugin_id, chunk.clone());
        chunk
            .call::<()>(())
            .map_err(|e| plugin_err(&plugin_id, "load_script", e))?;

        if let Ok(init) = lua.globals().get::<Function>("init") {
            match crate::invoke::invoke_function(&lua, &plugin_id, init, ()) {
                Ok(crate::invoke::InvokeOutcome::Done(_)) => {}
                Ok(crate::invoke::InvokeOutcome::Paused) => {
                    return Err(plugin_err(
                        &plugin_id,
                        "init",
                        "debugger paused during init; continue before using the session",
                    ));
                }
                Err(e) => return Err(plugin_err(&plugin_id, "init", e)),
            }
        }

        let mut sessions = SESSIONS
            .lock()
            .map_err(|e| plugin_err(&plugin_id, "sessions", e))?;
        sessions.insert(plugin_id.clone(), lua);
        Ok(())
    })
}

/// Create a session with no package modules (script only).
pub fn start_plugin(
    plugin_id: &str,
    script: &str,
    permissions: PluginPermissions,
    grants: PluginGrants,
) -> Result<(), String> {
    start_plugin_with_modules(plugin_id, script, HashMap::new(), permissions, grants)
}

fn inject_require(
    lua: &Lua,
    plugin_id: &str,
    modules: HashMap<String, String>,
) -> mlua::Result<()> {
    let modules = Arc::new(modules);
    let loaded: Arc<Mutex<HashMap<String, Value>>> = Arc::new(Mutex::new(HashMap::new()));
    let pid = plugin_id.to_string();

    let require_fn = lua.create_function(move |lua, name: String| {
        // Package-local only: modules registered with this plugin. No third-party /
        // filesystem package.path; PermissionGate is not involved for require.
        if let Ok(cache) = loaded.lock() {
            if let Some(v) = cache.get(&name) {
                return Ok(v.clone());
            }
        }

        let source = modules.get(&name).cloned().ok_or_else(|| {
            mlua::Error::runtime(format!(
                "module '{name}' not found in plugin '{pid}' package"
            ))
        })?;

        let chunk_name = format!("@{name}");
        #[cfg(feature = "debug-runtime")]
        let chunk = {
            let compiler = mlua::Compiler::new()
                .set_optimization_level(0)
                .set_debug_level(2);
            lua.load(&source)
                .set_name(&chunk_name)
                .set_compiler(compiler)
                .into_function()
                .map_err(|e| {
                    mlua::Error::runtime(format!("failed to load module '{name}': {e}"))
                })?
        };
        #[cfg(not(feature = "debug-runtime"))]
        let chunk = lua
            .load(&source)
            .set_name(&chunk_name)
            .into_function()
            .map_err(|e| mlua::Error::runtime(format!("failed to load module '{name}': {e}")))?;
        #[cfg(feature = "debug-runtime")]
        crate::debug::register_chunk(&pid, &chunk_name, chunk.clone());
        let result: Value = chunk.call(()).map_err(|e| {
            mlua::Error::runtime(format!("failed to load module '{name}': {e}"))
        })?;

        if let Ok(mut cache) = loaded.lock() {
            cache.insert(name, result.clone());
        }
        Ok(result)
    })?;

    lua.globals().set("require", require_fn)?;
    Ok(())
}

/// Start a session from a registered plugin id with explicit grants.
pub fn start_registered_plugin_with_grants(
    plugin_id: &str,
    grants: PluginGrants,
) -> Result<(), String> {
    start_registered_plugin_with_grants_locale(plugin_id, grants, None)
}

/// Start a registered plugin with grants and an optional ARB locale.
pub fn start_registered_plugin_with_grants_locale(
    plugin_id: &str,
    grants: PluginGrants,
    locale: Option<String>,
) -> Result<(), String> {
    let script = registry::get_script(plugin_id)
        .map_err(|e| plugin_err(plugin_id, "start_registered", e))?;
    let modules = registry::get_modules(plugin_id)
        .map_err(|e| plugin_err(plugin_id, "start_registered", e))?;
    let manifest = registry::get_plugin(plugin_id)
        .map_err(|e| plugin_err(plugin_id, "start_registered", e))?;
    let strings = registry::get_strings(plugin_id)
        .map_err(|e| plugin_err(plugin_id, "start_registered", e))?;
    start_plugin_with_modules_locale(
        plugin_id,
        &script,
        modules,
        manifest.permissions,
        grants,
        locale,
        strings,
    )
}

/// Start a session granting every permission the manifest requests.
pub fn start_registered_plugin(plugin_id: &str) -> Result<(), String> {
    start_registered_plugin_locale(plugin_id, None)
}

/// Start a registered plugin granting all requested APIs, with optional locale.
pub fn start_registered_plugin_locale(
    plugin_id: &str,
    locale: Option<String>,
) -> Result<(), String> {
    let manifest = registry::get_plugin(plugin_id)
        .map_err(|e| plugin_err(plugin_id, "start_registered", e))?;
    let grants = PluginGrants::all_requested(&manifest.permissions);
    start_registered_plugin_with_grants_locale(plugin_id, grants, locale)
}

/// Drop a plugin session.
pub fn stop_plugin(plugin_id: &str) -> Result<(), String> {
    diagnostic::install_diagnostic_hooks();
    let _op = PluginOpGuard::enter(plugin_id, "stop");
    #[cfg(feature = "debug-runtime")]
    crate::debug::on_session_stop(plugin_id);
    let mut sessions = SESSIONS.lock().map_err(|e| plugin_err(plugin_id, "stop", e))?;
    sessions.remove(plugin_id);
    PermissionGate::clear(plugin_id);
    if let Ok(slot) = SESSION_CLEANUP.lock() {
        for cleanup in slot.iter() {
            cleanup(plugin_id);
        }
    }
    Ok(())
}

/// Whether a session is currently running.
pub fn is_running(plugin_id: &str) -> Result<bool, String> {
    let sessions = SESSIONS.lock().map_err(|e| e.to_string())?;
    Ok(sessions.contains_key(plugin_id))
}

/// Call `render()` and return a [`PluginResponse`] (may be a debugger pause).
pub fn render_plugin(plugin_id: &str) -> Result<PluginResponse, String> {
    let plugin_id = plugin_id.to_string();
    call_protected(plugin_id.clone(), "render", move || {
        let _op = PluginOpGuard::enter(&plugin_id, "render");
        with_session(&plugin_id, |lua| match call_render(&plugin_id, lua)? {
            RenderOutcome::Done(widget_json) => Ok(PluginResponse {
                widget_json,
                provide_results: vec![],
                debug_pause_json: None,
            }),
            RenderOutcome::Paused => Ok(PluginResponse {
                widget_json: String::new(),
                provide_results: vec![],
                debug_pause_json: Some(debug_pause_json(&plugin_id).unwrap_or_else(|| "{}".into())),
            }),
        })
    })
}

/// Resume a parked debugger entrypoint. JSON:
/// `{ "status": "paused", "pause": ... }` or
/// `{ "status": "finished", "response": { widgetJson, provideResults } }`.
#[cfg(feature = "debug-runtime")]
pub fn debug_continue_round(plugin_id: &str) -> Result<String, String> {
    finish_debug_resume(plugin_id, crate::debug::continue_execution(plugin_id)?)
}

/// Single-step then possibly pause again. Same JSON shape as [`debug_continue_round`].
#[cfg(feature = "debug-runtime")]
pub fn debug_step_into_round(plugin_id: &str) -> Result<String, String> {
    finish_debug_resume(plugin_id, crate::debug::step_into(plugin_id)?)
}

/// Step over the current line (skip callee frames). Same JSON as [`debug_continue_round`].
#[cfg(feature = "debug-runtime")]
pub fn debug_step_over_round(plugin_id: &str) -> Result<String, String> {
    finish_debug_resume(plugin_id, crate::debug::step_over(plugin_id)?)
}

/// Step out of the current frame. Same JSON as [`debug_continue_round`].
#[cfg(feature = "debug-runtime")]
pub fn debug_step_out_round(plugin_id: &str) -> Result<String, String> {
    finish_debug_resume(plugin_id, crate::debug::step_out(plugin_id)?)
}

/// Async-friendly render: if the debugger parks, wait until continue finishes the round.
#[cfg(feature = "debug-runtime")]
pub fn render_plugin_await_debug(plugin_id: &str) -> Result<PluginResponse, String> {
    let rx = crate::debug::prepare_waiter(plugin_id);
    let first = render_plugin(plugin_id)?;
    if first.debug_pause_json.is_none() {
        crate::debug::cancel_waiter(plugin_id);
        return Ok(first);
    }
    match rx.recv() {
        Ok(Ok(json)) => parse_plugin_response_json(&json),
        Ok(Err(e)) => Err(e),
        Err(_) => Err(plugin_err(
            plugin_id,
            "render",
            "debug waiter closed before continue finished",
        )),
    }
}

#[cfg(feature = "debug-runtime")]
fn parse_plugin_response_json(json: &str) -> Result<PluginResponse, String> {
    let v: JsonValue =
        serde_json::from_str(json).map_err(|e| format!("invalid debug response JSON: {e}"))?;
    let widget_json = v
        .get("widgetJson")
        .or_else(|| v.get("widget_json"))
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .to_string();
    let provide_results = v
        .get("provideResults")
        .or_else(|| v.get("provide_results"))
        .and_then(|x| x.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|x| x.as_str().map(|s| s.to_string()))
                .collect()
        })
        .unwrap_or_default();
    let debug_pause_json = v
        .get("debugPauseJson")
        .or_else(|| v.get("debug_pause_json"))
        .and_then(|x| {
            if x.is_null() {
                None
            } else {
                Some(x.to_string())
            }
        });
    Ok(PluginResponse {
        widget_json,
        provide_results,
        debug_pause_json,
    })
}

#[cfg(feature = "debug-runtime")]
fn response_to_json(resp: &PluginResponse) -> String {
    serde_json::json!({
        "widgetJson": resp.widget_json,
        "provideResults": resp.provide_results,
        "debugPauseJson": resp.debug_pause_json,
    })
    .to_string()
}

#[cfg(feature = "debug-runtime")]
fn finish_debug_resume(
    plugin_id: &str,
    result: crate::debug::ContinueResult,
) -> Result<String, String> {
    use crate::debug::{ContinueResult, PauseKind};
    match result {
        ContinueResult::Paused(info) => {
            if let Ok(json) = serde_json::to_string(&info) {
                crate::debug::notify_pause(plugin_id, &json);
            }
            let pause = serde_json::to_value(&info).unwrap_or(JsonValue::Object(Default::default()));
            Ok(serde_json::json!({
                "status": "paused",
                "pause": pause,
            })
            .to_string())
        }
        ContinueResult::Finished {
            value,
            kind: PauseKind::Render,
        } => {
            let resp = with_session(plugin_id, |lua| {
                let widget_json = match value_to_widget_json(value) {
                    Ok(j) => j,
                    Err(e) => {
                        let _ = crate::actions::discard_frame(lua);
                        return Err(plugin_err(plugin_id, "render", e));
                    }
                };
                crate::actions::commit_frame(lua)
                    .map_err(|e| plugin_err(plugin_id, "render", e))?;
                Ok(PluginResponse {
                    widget_json,
                    provide_results: vec![],
                    debug_pause_json: None,
                })
            })?;
            let out = serde_json::json!({
                "status": "finished",
                "response": {
                    "widgetJson": resp.widget_json,
                    "provideResults": resp.provide_results,
                },
            })
            .to_string();
            crate::debug::complete_waiter(plugin_id, Ok(response_to_json(&resp)));
            Ok(out)
        }
        ContinueResult::Finished {
            value,
            kind: PauseKind::Event,
        } => {
            let intents = value_to_intents_json(value)
                .map_err(|e| plugin_err(plugin_id, "on_event", e))?;
            if let Some(pause) = extract_debug_pause(&intents) {
                crate::debug::notify_pause(plugin_id, &pause);
                return Ok(serde_json::json!({
                    "status": "paused",
                    "pause": serde_json::from_str::<JsonValue>(&pause).unwrap_or(JsonValue::Null),
                })
                .to_string());
            }
            let resp = drain_host_and_render(plugin_id, &intents)?;
            if let Some(ref pause) = resp.debug_pause_json {
                // Nested render parked — keep waiter open for the next continue.
                crate::debug::notify_pause(plugin_id, pause);
                return Ok(serde_json::json!({
                    "status": "paused",
                    "pause": serde_json::from_str::<JsonValue>(pause).unwrap_or(JsonValue::Null),
                })
                .to_string());
            }
            let out = serde_json::json!({
                "status": "finished",
                "response": {
                    "widgetJson": resp.widget_json,
                    "provideResults": resp.provide_results,
                },
            })
            .to_string();
            crate::debug::complete_waiter(plugin_id, Ok(response_to_json(&resp)));
            Ok(out)
        }
    }
}

/// Deliver a UI event JSON object to `on_event` (or a reserved `action`), drain
/// host intents, re-render.
pub fn plugin_on_event(
    plugin_id: &str,
    event_json: &str,
    fields_json: Option<&str>,
) -> Result<PluginResponse, String> {
    let plugin_id = plugin_id.to_string();
    let event_json = event_json.to_string();
    let fields_json = fields_json.map(|s| s.to_string());
    call_protected(plugin_id.clone(), "on_event", move || {
        let _op = PluginOpGuard::enter(&plugin_id, "on_event");
        if let Some(fields) = fields_json.as_deref() {
            let trimmed = fields.trim();
            if !trimmed.is_empty() && trimmed != "null" {
                with_session(&plugin_id, |lua| call_flush_state(&plugin_id, lua, trimmed))?;
            }
        }

        let event: JsonValue = serde_json::from_str(&event_json).map_err(|e| {
            plugin_err(
                &plugin_id,
                "on_event",
                format!("invalid event JSON: {e}"),
            )
        })?;

        let intents = with_session(&plugin_id, |lua| {
            if let Some(action_intents) =
                crate::actions::try_invoke_action(lua, &plugin_id, &event)
                    .map_err(|e| plugin_err(&plugin_id, "action", e))?
            {
                return Ok(action_intents);
            }
            call_handler(&plugin_id, lua, "on_event", &event_json)
        })?;
        if let Some(pause) = extract_debug_pause(&intents) {
            return Ok(PluginResponse {
                widget_json: String::new(),
                provide_results: vec![],
                debug_pause_json: Some(pause),
            });
        }
        drain_host_and_render(&plugin_id, &intents)
    })
}

fn extract_debug_pause(intents_json: &str) -> Option<String> {
    let v: JsonValue = serde_json::from_str(intents_json).ok()?;
    let arr = v.as_array()?;
    let first = arr.first()?;
    if first.get("__fluau_debug_paused")?.as_bool()? {
        first
            .get("pause")
            .and_then(|p| {
                if p.is_null() {
                    Some("{}".to_string())
                } else if let Some(s) = p.as_str() {
                    Some(s.to_string())
                } else {
                    Some(p.to_string())
                }
            })
            .or_else(|| Some("{}".to_string()))
    } else {
        None
    }
}

/// Capability / headless call: `dispatch(method, args)` in Lua.
pub fn call_plugin(
    plugin_id: &str,
    method: &str,
    args_json: &str,
) -> Result<String, String> {
    let plugin_id = plugin_id.to_string();
    let method = method.to_string();
    let args_json = args_json.to_string();
    let op = format!("dispatch({method})");
    call_protected(plugin_id.clone(), op.clone(), move || {
        let _op = PluginOpGuard::enter(&plugin_id, &op);
        if !is_running(&plugin_id)? {
            start_registered_plugin(&plugin_id)?;
        }

        with_session(&plugin_id, |lua| {
            let dispatch: Function = lua.globals().get("dispatch").map_err(|_| {
                plugin_err(
                    &plugin_id,
                    "dispatch",
                    "plugin must define dispatch(method, args) for capability calls",
                )
            })?;

            let args: JsonValue = serde_json::from_str(if args_json.trim().is_empty() {
                "{}"
            } else {
                args_json.as_str()
            })
            .map_err(|e| plugin_err(&plugin_id, "dispatch", format!("invalid args JSON: {e}")))?;
            let lua_args = json_to_lua(lua, &args)
                .map_err(|e| plugin_err(&plugin_id, "dispatch", e))?;

            match crate::invoke::invoke_function(
                lua,
                &plugin_id,
                dispatch,
                (method.clone(), lua_args),
            )
            .map_err(|e| plugin_err(&plugin_id, &op, e))?
            {
                crate::invoke::InvokeOutcome::Done(result) => value_to_capability_json(result)
                    .map_err(|e| plugin_err(&plugin_id, "dispatch", e)),
                crate::invoke::InvokeOutcome::Paused => {
                    let pause = debug_pause_json(&plugin_id);
                    // Encode pause as a JSON object the host can detect.
                    Ok(serde_json::json!({
                        "__fluau_debug_paused": true,
                        "pause": pause,
                    })
                    .to_string())
                }
            }
        })
    })
}

fn drain_host_and_render(
    plugin_id: &str,
    initial_intents_json: &str,
) -> Result<PluginResponse, String> {
    let mut provide_results = Vec::new();
    let mut pending = parse_intents(plugin_id, initial_intents_json)?;

    for _ in 0..16 {
        if pending.is_empty() {
            break;
        }

        let mut next_pending: Vec<JsonValue> = Vec::new();
        for intent in pending {
            match host::execute_intent(plugin_id, &intent)
                .map_err(|e| plugin_err(plugin_id, "host_intent", e))?
            {
                IntentOutcome::ProvideResult { value, ack } => {
                    provide_results.push(value);
                    let more = with_session(plugin_id, |lua| {
                        call_handler(plugin_id, lua, "on_host_result", &ack.to_string())
                    })?;
                    next_pending.extend(parse_intents(plugin_id, &more)?);
                }
                IntentOutcome::HostResult(result) => {
                    let more = with_session(plugin_id, |lua| {
                        call_handler(plugin_id, lua, "on_host_result", &result.to_string())
                    })?;
                    next_pending.extend(parse_intents(plugin_id, &more)?);
                }
            }
        }
        pending = next_pending;
    }

    let mut resp = render_plugin(plugin_id)?;
    if !provide_results.is_empty() {
        let mut merged = provide_results;
        merged.append(&mut resp.provide_results);
        resp.provide_results = merged;
    }
    Ok(resp)
}

fn debug_pause_json(plugin_id: &str) -> Option<String> {
    #[cfg(feature = "debug-runtime")]
    {
        crate::debug::controller_pause_json(plugin_id)
    }
    #[cfg(not(feature = "debug-runtime"))]
    {
        let _ = plugin_id;
        None
    }
}

/// Clone the session Lua handle (for debugger attach).
pub fn session_lua(plugin_id: &str) -> Result<Lua, String> {
    with_session(plugin_id, |lua| Ok(lua.clone()))
}

fn parse_intents(plugin_id: &str, intents_json: &str) -> Result<Vec<JsonValue>, String> {
    let trimmed = intents_json.trim();
    if trimmed.is_empty() || trimmed == "null" {
        return Ok(vec![]);
    }
    let decoded: JsonValue = serde_json::from_str(trimmed)
        .map_err(|e| plugin_err(plugin_id, "parse_intents", format!("invalid intents JSON: {e}")))?;
    match decoded {
        JsonValue::Array(arr) => Ok(arr),
        JsonValue::Object(_) => Ok(vec![decoded]),
        _ => Ok(vec![]),
    }
}

/// Clone the session `Lua` handle under a short lock, then run `f` without holding `SESSIONS`.
fn with_session<T>(
    plugin_id: &str,
    f: impl FnOnce(&Lua) -> Result<T, String>,
) -> Result<T, String> {
    let lua = {
        let sessions = SESSIONS
            .lock()
            .map_err(|e| plugin_err(plugin_id, "sessions", e))?;
        sessions
            .get(plugin_id)
            .cloned()
            .ok_or_else(|| plugin_err(plugin_id, "sessions", "plugin session not found"))?
    };
    f(&lua)
}

enum RenderOutcome {
    Done(String),
    Paused,
}

fn call_render(plugin_id: &str, lua: &Lua) -> Result<RenderOutcome, String> {
    crate::actions::begin_frame(lua)
        .map_err(|e| plugin_err(plugin_id, "render", e))?;

    let render: Function = match lua.globals().get("render") {
        Ok(f) => f,
        Err(_) => {
            crate::actions::discard_frame(lua);
            return Err(plugin_err(
                plugin_id,
                "render",
                "plugin must define render()",
            ));
        }
    };

    #[cfg(feature = "debug-runtime")]
    crate::debug::set_pause_kind(plugin_id, crate::debug::PauseKind::Render);

    let result = match crate::invoke::invoke_function(lua, plugin_id, render, ()) {
        Ok(crate::invoke::InvokeOutcome::Done(v)) => v,
        Ok(crate::invoke::InvokeOutcome::Paused) => {
            // Keep staging frame open until continue finishes or detach.
            return Ok(RenderOutcome::Paused);
        }
        Err(e) => {
            crate::actions::discard_frame(lua);
            return Err(plugin_err(plugin_id, "render", e));
        }
    };

    let widget_json = match value_to_widget_json(result) {
        Ok(j) => j,
        Err(e) => {
            crate::actions::discard_frame(lua);
            return Err(plugin_err(plugin_id, "render", e));
        }
    };

    crate::actions::commit_frame(lua)
        .map_err(|e| plugin_err(plugin_id, "render", e))?;
    Ok(RenderOutcome::Done(widget_json))
}

fn call_flush_state(plugin_id: &str, lua: &Lua, fields_json: &str) -> Result<(), String> {
    let Ok(flush) = lua.globals().get::<Function>("flush_state") else {
        return Ok(());
    };
    let payload: JsonValue = serde_json::from_str(fields_json)
        .map_err(|e| plugin_err(plugin_id, "flush_state", format!("invalid fields JSON: {e}")))?;
    let lua_payload =
        json_to_lua(lua, &payload).map_err(|e| plugin_err(plugin_id, "flush_state", e))?;
    flush
        .call::<()>(lua_payload)
        .map_err(|e| plugin_err(plugin_id, "flush_state", e))?;
    Ok(())
}

fn call_handler(
    plugin_id: &str,
    lua: &Lua,
    name: &str,
    payload_json: &str,
) -> Result<String, String> {
    let Ok(handler) = lua.globals().get::<Function>(name) else {
        return Ok("[]".to_string());
    };

    let payload: JsonValue = serde_json::from_str(payload_json).map_err(|e| {
        plugin_err(
            plugin_id,
            name,
            format!("invalid JSON payload: {e}"),
        )
    })?;
    let lua_payload =
        json_to_lua(lua, &payload).map_err(|e| plugin_err(plugin_id, name, e))?;

    #[cfg(feature = "debug-runtime")]
    crate::debug::set_pause_kind(plugin_id, crate::debug::PauseKind::Event);

    match crate::invoke::invoke_function(lua, plugin_id, handler, lua_payload)
        .map_err(|e| plugin_err(plugin_id, name, e))?
    {
        crate::invoke::InvokeOutcome::Done(result) => {
            value_to_intents_json(result).map_err(|e| plugin_err(plugin_id, name, e))
        }
        crate::invoke::InvokeOutcome::Paused => {
            // Signal pause to plugin_on_event via a reserved intents marker.
            Ok(serde_json::json!([{
                "__fluau_debug_paused": true,
                "pause": debug_pause_json(plugin_id),
            }])
            .to_string())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::registry::{PluginGrants, PluginPermissions};

    #[test]
    fn plugin_err_includes_id_and_op() {
        let msg = plugin_err("hello", "render", "boom");
        assert!(msg.contains("[hello]"));
        assert!(msg.contains("render"));
        assert!(msg.contains("boom"));
    }

    #[test]
    fn render_error_includes_plugin_id_and_message() {
        diagnostic::install_diagnostic_hooks();
        let id = "err_plugin";
        let script = r#"
            function render()
                error("intentional failure")
            end
        "#;
        start_plugin(
            id,
            script,
            PluginPermissions::default(),
            PluginGrants::default(),
        )
        .expect("start");
        let err = render_plugin(id).expect_err("render should fail");
        assert!(err.contains("[err_plugin]"), "{err}");
        assert!(err.contains("render"), "{err}");
        assert!(err.contains("intentional failure"), "{err}");
        let _ = stop_plugin(id);
    }

    #[test]
    fn reserved_action_event_invokes_handler_without_on_event() {
        diagnostic::install_diagnostic_hooks();
        let id = "action_plugin";
        let script = r#"
            local count = 0
            function render()
                ui.action(function()
                    count = count + 1
                end)
                return '{"type":"Text","text":"' .. tostring(count) .. '"}'
            end
        "#;
        start_plugin(
            id,
            script,
            PluginPermissions::default(),
            PluginGrants::default(),
        )
        .expect("start");
        let first = render_plugin(id).expect("render");
        assert!(
            first.widget_json.contains("\"text\":\"0\""),
            "{}",
            first.widget_json
        );

        let resp = plugin_on_event(id, r#"{"type":"action","id":"a1"}"#, None)
            .expect("action event");
        assert!(
            resp.widget_json.contains("\"text\":\"1\""),
            "{}",
            resp.widget_json
        );
        let _ = stop_plugin(id);
    }
}
