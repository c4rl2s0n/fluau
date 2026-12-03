#![cfg(feature = "debug-runtime")]

use crate::debug::{self, ContinueResult};
use crate::invoke::{invoke_function, InvokeOutcome};
use mlua::{Lua, Value};

#[test]
fn breakpoint_pauses_and_continue_finishes() {
    let lua = Lua::new();
    let main = lua
        .load(
            r#"
local x = 1
local y = x + 2
local z = y + 3
return z
"#,
        )
        .set_name("@bp")
        .set_compiler(mlua::Compiler::new().set_optimization_level(0).set_debug_level(2))
        .into_function()
        .unwrap();

    let plugin_id = "bp-test";
    debug::register_chunk(plugin_id, "@bp", main.clone());
    debug::attach(plugin_id, &lua).unwrap();
    let placed = debug::set_breakpoint(plugin_id, "@bp", 3).unwrap();
    assert!(placed >= 2);

    match invoke_function(&lua, plugin_id, main, ()).unwrap() {
        InvokeOutcome::Paused => {}
        InvokeOutcome::Done(v) => panic!("expected pause, got done {v:?}"),
    }

    let frames = debug::stack(plugin_id).unwrap();
    assert!(!frames.is_empty(), "expected stack frames at pause");
    assert!(
        frames[0].source.contains("@bp"),
        "expected non-empty chunk source, got {:?}",
        frames[0].source
    );

    // Continue until finished (may hit same line again — continue loops).
    let mut finished = false;
    for _ in 0..16 {
        match debug::continue_execution(plugin_id).unwrap() {
            ContinueResult::Finished { value, .. } => {
                assert_eq!(value, Value::Integer(6));
                finished = true;
                break;
            }
            ContinueResult::Paused(_) => continue,
        }
    }
    assert!(finished, "expected script to finish after continues");
    debug::detach(plugin_id).unwrap();
}

#[test]
fn step_into_pauses_on_next_line_without_second_breakpoint() {
    let lua = Lua::new();
    let main = lua
        .load(
            r#"
local a = 1
local b = a + 1
local c = b + 1
local d = c + 1
return d
"#,
        )
        .set_name("@step")
        .set_compiler(mlua::Compiler::new().set_optimization_level(0).set_debug_level(2))
        .into_function()
        .unwrap();

    let plugin_id = "step-test";
    debug::register_chunk(plugin_id, "@step", main.clone());
    debug::attach(plugin_id, &lua).unwrap();
    // Only one breakpoint — step must stop without another BP.
    let placed = debug::set_breakpoint(plugin_id, "@step", 3).unwrap();
    assert!(placed >= 2, "placed={placed}");

    match invoke_function(&lua, plugin_id, main, ()).unwrap() {
        InvokeOutcome::Paused => {}
        InvokeOutcome::Done(v) => panic!("expected pause, got done {v:?}"),
    }
    let bp_line = debug::stack(plugin_id).unwrap()[0].line;
    assert!(bp_line > 0, "bp_line={bp_line}");

    match debug::step_into(plugin_id).unwrap() {
        ContinueResult::Paused(info) => {
            assert_eq!(info.reason, "step");
            assert!(
                !info.frames.is_empty(),
                "expected frames after step: {info:?}"
            );
            let line = info.frames[0].line;
            assert!(
                line > bp_line,
                "expected line after BP ({bp_line}), got {line}"
            );
        }
        ContinueResult::Finished { value, .. } => {
            panic!("step behaved like continue; finished with {value:?}");
        }
    }

    debug::detach(plugin_id).unwrap();
}

#[test]
fn step_over_skips_callee_body() {
    let lua = Lua::new();
    let main = lua
        .load(
            r#"
local function inner()
  local x = 1
  local y = x + 1
  return y
end
local a = 1
local b = inner()
local c = b + 1
return c
"#,
        )
        .set_name("@over")
        .set_compiler(mlua::Compiler::new().set_optimization_level(0).set_debug_level(2))
        .into_function()
        .unwrap();

    let plugin_id = "over-test";
    debug::register_chunk(plugin_id, "@over", main.clone());
    debug::attach(plugin_id, &lua).unwrap();
    // Break on the call site `local b = inner()`.
    let placed = debug::set_breakpoint(plugin_id, "@over", 7).unwrap();
    assert!(placed >= 6, "placed={placed}");

    match invoke_function(&lua, plugin_id, main, ()).unwrap() {
        InvokeOutcome::Paused => {}
        InvokeOutcome::Done(v) => panic!("expected pause, got done {v:?}"),
    }
    let bp_line = debug::stack(plugin_id).unwrap()[0].line;
    let bp_depth = debug::stack(plugin_id).unwrap().len();

    match debug::step_over(plugin_id).unwrap() {
        ContinueResult::Paused(info) => {
            assert_eq!(info.reason, "step");
            let line = info.frames[0].line;
            let depth = info.frames.len();
            assert!(
                depth <= bp_depth,
                "step-over entered callee: depth {depth} > {bp_depth}, frames={:?}",
                info.frames
            );
            assert!(
                line > bp_line,
                "expected line after call ({bp_line}), got {line}"
            );
            assert!(
                !info.frames[0].name.contains("inner"),
                "paused inside inner: {:?}",
                info.frames[0]
            );
        }
        ContinueResult::Finished { value, .. } => {
            panic!("step-over finished early with {value:?}");
        }
    }

    debug::detach(plugin_id).unwrap();
}

#[test]
fn step_out_returns_to_caller() {
    let lua = Lua::new();
    let main = lua
        .load(
            r#"
local function inner()
  local x = 1
  local y = x + 1
  return y
end
local a = 1
local b = inner()
local c = b + 1
return c
"#,
        )
        .set_name("@out")
        .set_compiler(mlua::Compiler::new().set_optimization_level(0).set_debug_level(2))
        .into_function()
        .unwrap();

    let plugin_id = "out-test";
    debug::register_chunk(plugin_id, "@out", main.clone());
    debug::attach(plugin_id, &lua).unwrap();
    // Break inside `inner` on `local x = 1`.
    let placed = debug::set_breakpoint(plugin_id, "@out", 3).unwrap();
    assert!(placed >= 2, "placed={placed}");

    match invoke_function(&lua, plugin_id, main, ()).unwrap() {
        InvokeOutcome::Paused => {}
        InvokeOutcome::Done(v) => panic!("expected pause, got done {v:?}"),
    }
    let frames_at_bp = debug::stack(plugin_id).unwrap();
    let bp_depth = frames_at_bp.len();
    assert!(bp_depth >= 2, "expected nested frame, got {frames_at_bp:?}");

    match debug::step_out(plugin_id).unwrap() {
        ContinueResult::Paused(info) => {
            assert_eq!(info.reason, "step");
            assert!(
                info.frames.len() < bp_depth,
                "expected shallower stack after step-out: before={bp_depth} after={:?}",
                info.frames
            );
        }
        ContinueResult::Finished { value, .. } => {
            // Valid if the caller has no further stoppable line before return.
            assert_eq!(value, Value::Integer(3));
        }
    }

    debug::detach(plugin_id).unwrap();
}

#[test]
fn pause_inside_closure_exposes_upvalue() {
    let lua = Lua::new();
    let main = lua
        .load(
            r#"
local count = 42
local function bump()
  local next = count + 1
  return next
end
return bump()
"#,
        )
        .set_name("@upv")
        .set_compiler(mlua::Compiler::new().set_optimization_level(0).set_debug_level(2))
        .into_function()
        .unwrap();

    let plugin_id = "upv-test";
    debug::register_chunk(plugin_id, "@upv", main.clone());
    debug::attach(plugin_id, &lua).unwrap();
    // Line with `local next = count + 1` inside the closure.
    let placed = debug::set_breakpoint(plugin_id, "@upv", 4).unwrap();
    assert!(placed >= 3, "placed={placed}");

    match invoke_function(&lua, plugin_id, main, ()).unwrap() {
        InvokeOutcome::Paused => {}
        InvokeOutcome::Done(v) => panic!("expected pause, got done {v:?}"),
    }

    let frames = debug::stack(plugin_id).unwrap();
    assert!(!frames.is_empty());
    assert!(
        frames[0].source.contains("@upv"),
        "source={:?}",
        frames[0].source
    );
    let count = frames[0]
        .locals
        .iter()
        .find(|l| l.name == "count")
        .unwrap_or_else(|| panic!("expected upvalue count in {:?}", frames[0].locals));
    assert_eq!(count.kind, "upvalue");
    assert_eq!(count.value, serde_json::json!(42));

    debug::detach(plugin_id).unwrap();
}

#[test]
fn render_pause_continue_commits_widget() {
    use crate::registry::{PluginGrants, PluginPermissions};
    use crate::session::{
        debug_continue_round, render_plugin, start_plugin, stop_plugin,
    };

    let id = "render-bp";
    let script = r#"
function render()
  local a = 1
  local b = a + 1
  return '{"type":"Text","text":"' .. tostring(b) .. '"}'
end
"#;
    start_plugin(
        id,
        script,
        PluginPermissions::default(),
        PluginGrants::default(),
    )
    .expect("start");

    let lua = crate::session::session_lua(id).unwrap();
    debug::attach(id, &lua).unwrap();
    // Line with `local b = a + 1` (approx).
    let placed = debug::set_breakpoint(id, &format!("@{id}"), 3).unwrap();
    assert!(placed >= 2, "placed={placed}");

    let paused = render_plugin(id).expect("render pause");
    assert!(
        paused.debug_pause_json.is_some(),
        "expected debug pause, got widget={}",
        paused.widget_json
    );
    assert!(paused.widget_json.is_empty());

    let mut finished_widget = None;
    for _ in 0..16 {
        let raw = debug_continue_round(id).unwrap();
        let v: serde_json::Value = serde_json::from_str(&raw).unwrap();
        match v.get("status").and_then(|s| s.as_str()) {
            Some("paused") => continue,
            Some("finished") => {
                finished_widget = v
                    .pointer("/response/widgetJson")
                    .and_then(|w| w.as_str())
                    .map(|s| s.to_string());
                break;
            }
            other => panic!("unexpected continue status {other:?} raw={raw}"),
        }
    }
    let widget = finished_widget.expect("expected finished response.widgetJson");
    assert!(widget.contains("\"text\":\"2\""), "{widget}");

    debug::detach(id).unwrap();
    let _ = stop_plugin(id);
}

#[test]
fn pause_listener_and_waiter_complete_on_continue() {
    use crate::registry::{PluginGrants, PluginPermissions};
    use crate::session::{
        debug_continue_round, render_plugin_await_debug, start_plugin, stop_plugin,
    };
    use std::sync::{Arc, Mutex};
    use std::thread;
    use std::time::Duration;

    let id = "await-bp";
    let script = r#"
function render()
  local a = 1
  local b = a + 1
  return '{"type":"Text","text":"' .. tostring(b) .. '"}'
end
"#;
    start_plugin(
        id,
        script,
        PluginPermissions::default(),
        PluginGrants::default(),
    )
    .expect("start");

    let lua = crate::session::session_lua(id).unwrap();
    debug::attach(id, &lua).unwrap();
    let placed = debug::set_breakpoint(id, &format!("@{id}"), 3).unwrap();
    assert!(placed >= 2, "placed={placed}");

    let pauses = Arc::new(Mutex::new(Vec::<String>::new()));
    let pauses_cb = pauses.clone();
    debug::set_pause_listener(Some(Arc::new(move |plugin_id, pause_json| {
        pauses_cb
            .lock()
            .unwrap()
            .push(format!("{plugin_id}:{pause_json}"));
    })));

    let plugin = id.to_string();
    let join = thread::spawn(move || render_plugin_await_debug(&plugin));

    // Wait until the pause listener fires, then continue until finished.
    for _ in 0..50 {
        if !pauses.lock().unwrap().is_empty() {
            break;
        }
        thread::sleep(Duration::from_millis(20));
    }
    assert!(
        !pauses.lock().unwrap().is_empty(),
        "expected out-of-band pause notify"
    );

    let mut finished = false;
    for _ in 0..16 {
        let raw = debug_continue_round(id).unwrap();
        let v: serde_json::Value = serde_json::from_str(&raw).unwrap();
        match v.get("status").and_then(|s| s.as_str()) {
            Some("paused") => continue,
            Some("finished") => {
                assert!(v.pointer("/response/widgetJson").is_some());
                finished = true;
                break;
            }
            other => panic!("unexpected continue status {other:?} raw={raw}"),
        }
    }
    assert!(finished, "expected finished continue");

    let resp = join.join().expect("thread").expect("await render");
    assert!(
        resp.widget_json.contains("\"text\":\"2\""),
        "{}",
        resp.widget_json
    );
    assert!(resp.debug_pause_json.is_none());

    debug::set_pause_listener(None);
    debug::detach(id).unwrap();
    let _ = stop_plugin(id);
}
