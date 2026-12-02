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
    debug::register_main_chunk(plugin_id, main.clone());
    debug::attach(plugin_id, &lua).unwrap();
    let placed = debug::set_breakpoint(plugin_id, "@bp", 3).unwrap();
    assert!(placed >= 2);

    match invoke_function(&lua, plugin_id, main, ()).unwrap() {
        InvokeOutcome::Paused => {}
        InvokeOutcome::Done(v) => panic!("expected pause, got done {v:?}"),
    }

    let frames = debug::stack(plugin_id).unwrap();
    assert!(!frames.is_empty(), "expected stack frames at pause");

    // Continue until finished (may hit same line again — continue loops).
    let mut finished = false;
    for _ in 0..16 {
        match debug::continue_execution(plugin_id).unwrap() {
            ContinueResult::Finished(v) => {
                assert_eq!(v, Value::Integer(6));
                finished = true;
                break;
            }
            ContinueResult::Paused(_) => continue,
        }
    }
    assert!(finished, "expected script to finish after continues");
    debug::detach(plugin_id).unwrap();
}
