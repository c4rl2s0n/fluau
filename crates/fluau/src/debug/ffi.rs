//! Thin unsafe wrappers over Luau debug APIs via `mlua::ffi`.
//!
//! Important: do **not** overwrite `lua_Callbacks::userdata` — mlua owns it.
//! We key sessions by the `lua_callbacks` pointer identity instead.
//!
//! Pause uses `lua_yield` (not `lua_break`) so mlua's `Thread::resume` treats the
//! status as `LUA_YIELD` / resumable. `LUA_BREAK` is not modeled in mlua 0.10.

use mlua::{ffi, Lua};
use std::os::raw::{c_char, c_int};
use std::sync::Mutex;

use super::controller::{self, PauseReason};

lazy_static::lazy_static! {
    /// Maps `lua_callbacks(L) as usize` → plugin_id for the VM.
    static ref VM_PLUGINS: Mutex<std::collections::HashMap<usize, String>> =
        Mutex::new(std::collections::HashMap::new());
}

pub(crate) fn vm_key(state: *mut ffi::lua_State) -> usize {
    unsafe { ffi::lua_callbacks(state) as usize }
}

pub(crate) fn register_vm(lua: &Lua, plugin_id: &str) -> Result<(), String> {
    unsafe {
        lua.exec_raw::<()>((), |state| {
            let key = ffi::lua_callbacks(state) as usize;
            if let Ok(mut map) = VM_PLUGINS.lock() {
                map.insert(key, plugin_id.to_string());
            }
            // Install debug callbacks (do not touch userdata / interrupt).
            let cbs = ffi::lua_callbacks(state);
            (*cbs).debugbreak = Some(on_debug_break);
            (*cbs).debugstep = Some(on_debug_step);
        })
        .map_err(|e| format!("register debug vm: {e}"))
    }
}

pub(crate) fn unregister_vm(lua: &Lua) {
    let _ = unsafe {
        lua.exec_raw::<()>((), |state| {
            let key = ffi::lua_callbacks(state) as usize;
            if let Ok(mut map) = VM_PLUGINS.lock() {
                map.remove(&key);
            }
            let cbs = ffi::lua_callbacks(state);
            (*cbs).debugbreak = None;
            (*cbs).debugstep = None;
            ffi::lua_singlestep(state, 0);
        })
    };
}

/// Toggle Luau `singlestep` on a specific coroutine thread.
///
/// Luau stores the flag per-`lua_State`; entrypoints run on a Thread created in
/// [`super::invoke`], so enabling it only on the host main state has no effect.
pub(crate) fn set_single_step_thread(
    lua: &Lua,
    thread: &mlua::Thread,
    enabled: bool,
) -> Result<(), String> {
    unsafe {
        lua.exec_raw::<()>(thread.clone(), |state| {
            let co = ffi::lua_tothread(state, -1);
            if !co.is_null() {
                ffi::lua_singlestep(co, if enabled { 1 } else { 0 });
            }
            // Leave zero results for `FromLuaMulti` `()`.
            ffi::lua_pop(state, 1);
        })
        .map_err(|e| format!("singlestep thread: {e}"))
    }
}

/// Place or clear a breakpoint on `func` at `line`. Returns the actual line or None.
pub(crate) fn function_breakpoint(
    lua: &Lua,
    func: &mlua::Function,
    line: i32,
    enabled: bool,
) -> Result<Option<i32>, String> {
    unsafe {
        lua.exec_raw(func.clone(), |state| {
            // `func` was pushed as the sole argument; it is at the top of the stack.
            let placed = ffi::lua_breakpoint(
                state,
                -1,
                line as c_int,
                if enabled { 1 } else { 0 },
            );
            ffi::lua_pop(state, 1); // remove function so only the result remains
            if placed < 0 {
                ffi::lua_pushnil(state);
            } else {
                ffi::lua_pushinteger(state, placed as ffi::lua_Integer);
            }
        })
        .map(|v: Option<i32>| v)
        .map_err(|e| format!("breakpoint: {e}"))
    }
}

unsafe extern "C-unwind" fn on_debug_break(state: *mut ffi::lua_State, ar: *mut ffi::lua_Debug) {
    handle_pause(state, ar, PauseReason::Breakpoint);
}

unsafe extern "C-unwind" fn on_debug_step(state: *mut ffi::lua_State, ar: *mut ffi::lua_Debug) {
    handle_pause(state, ar, PauseReason::Step);
}

unsafe fn handle_pause(
    state: *mut ffi::lua_State,
    ar: *mut ffi::lua_Debug,
    reason: PauseReason,
) {
    let key = vm_key(state);
    let plugin_id = match VM_PLUGINS.lock() {
        Ok(map) => map.get(&key).cloned(),
        Err(_) => None,
    };
    let Some(plugin_id) = plugin_id else {
        return;
    };

    // Skip if controller asked to ignore the next break (resume past same BP).
    if controller::should_skip_break(&plugin_id) {
        return;
    }

    let line = if !ar.is_null() {
        (*ar).currentline
    } else {
        -1
    };
    let depth = ffi::lua_stackdepth(state);
    // Instruction-level debugstep often stays on the same source line; step-over
    // also skips callee frames — keep running until the intent says pause.
    if reason == PauseReason::Step && controller::should_ignore_step(&plugin_id, line, depth) {
        return;
    }

    let snapshot = snapshot_pause(state, ar, reason);
    controller::record_pause(&plugin_id, snapshot);

    // Yield so mlua Thread::resume returns cleanly (LUA_YIELD).
    ffi::lua_yield(state, 0);
}

unsafe fn snapshot_pause(
    state: *mut ffi::lua_State,
    ar: *mut ffi::lua_Debug,
    reason: PauseReason,
) -> controller::PauseSnapshot {
    let mut frames = Vec::new();
    let depth = ffi::lua_stackdepth(state);
    for level in 0..depth.min(32) {
        let mut info: ffi::lua_Debug = std::mem::zeroed();
        // "nslf" — name, source, line, push function (Luau requires lowercase `s`).
        if ffi::lua_getinfo(state, level, cstr_what(), &mut info) == 0 {
            break;
        }
        let source = cstr(info.source).unwrap_or_default();
        let name = cstr(info.name).unwrap_or_else(|| "?".into());
        let what = cstr(info.what).unwrap_or_default();
        let line = if level == 0 && !ar.is_null() {
            (*ar).currentline
        } else {
            info.currentline
        };

        let mut locals = Vec::new();
        let mut seen = std::collections::HashSet::<String>::new();

        let mut n = 1;
        loop {
            let name_ptr = ffi::lua_getlocal(state, level, n);
            if name_ptr.is_null() {
                break;
            }
            let lname = cstr(name_ptr).unwrap_or_else(|| format!("[{n}]"));
            let val = pop_local_json(state);
            if is_inspectable_name(&lname) && seen.insert(lname.clone()) {
                locals.push(controller::LocalBinding {
                    name: lname,
                    value: val,
                    kind: "local".into(),
                });
            }
            n += 1;
        }

        // Function for this frame was pushed by getinfo 'f'; top of stack.
        let mut u = 1;
        loop {
            let name_ptr = ffi::lua_getupvalue(state, -1, u);
            if name_ptr.is_null() {
                break;
            }
            let uname = cstr(name_ptr).unwrap_or_else(|| format!("[up{u}]"));
            let val = pop_local_json(state);
            if is_inspectable_name(&uname) && seen.insert(uname.clone()) {
                locals.push(controller::LocalBinding {
                    name: uname,
                    value: val,
                    kind: "upvalue".into(),
                });
            }
            u += 1;
        }
        ffi::lua_pop(state, 1); // pop function from getinfo 'f'

        frames.push(controller::StackFrame {
            level: level as u32,
            name,
            source,
            what,
            line,
            locals,
        });
    }

    controller::PauseSnapshot { reason, frames }
}

fn is_inspectable_name(name: &str) -> bool {
    !name.is_empty() && name != "(*temporary)"
}

unsafe fn pop_local_json(state: *mut ffi::lua_State) -> serde_json::Value {
    // Value is on top of stack from lua_getlocal.
    let v = match ffi::lua_type(state, -1) {
        ffi::LUA_TNIL => serde_json::Value::Null,
        ffi::LUA_TBOOLEAN => serde_json::Value::Bool(ffi::lua_toboolean(state, -1) != 0),
        ffi::LUA_TNUMBER => {
            if ffi::lua_isinteger(state, -1) != 0 {
                serde_json::json!(ffi::lua_tointeger(state, -1))
            } else {
                serde_json::Number::from_f64(ffi::lua_tonumber(state, -1))
                    .map(serde_json::Value::Number)
                    .unwrap_or(serde_json::Value::Null)
            }
        }
        ffi::LUA_TSTRING => {
            let mut len = 0;
            let ptr = ffi::lua_tolstring(state, -1, &mut len);
            if ptr.is_null() {
                serde_json::Value::String(String::new())
            } else {
                let bytes = std::slice::from_raw_parts(ptr as *const u8, len);
                serde_json::Value::String(String::from_utf8_lossy(bytes).into_owned())
            }
        }
        ffi::LUA_TTABLE => serde_json::json!({ "__type": "table" }),
        ffi::LUA_TFUNCTION => serde_json::json!({ "__type": "function" }),
        ffi::LUA_TUSERDATA => serde_json::json!({ "__type": "userdata" }),
        ffi::LUA_TTHREAD => serde_json::json!({ "__type": "thread" }),
        _ => serde_json::json!({ "__type": "unknown" }),
    };
    ffi::lua_pop(state, 1);
    v
}

unsafe fn cstr(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    Some(
        std::ffi::CStr::from_ptr(ptr)
            .to_string_lossy()
            .into_owned(),
    )
}

fn cstr_what() -> *const c_char {
    // Luau: n=name, s=source, l=line, f=push function (capital S is ignored).
    b"nslf\0".as_ptr() as *const c_char
}
