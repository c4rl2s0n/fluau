//! Tools-only Luau plugin runtime for Flutter hosts.
//!
//! Concrete HostAPIs and UI widget catalogs are registered by the app via [`setup`]
//! (requires the `runtime` feature, enabled by default).
//!
//! Enable `stub-gen` (without `runtime`) from `build.rs` to emit Luau host stubs.

#![cfg_attr(not(feature = "runtime"), allow(unused_imports))]

#[cfg(feature = "runtime")]
pub mod actions;
#[cfg(feature = "debug-runtime")]
pub mod debug;
#[cfg(feature = "runtime")]
pub mod diagnostic;
#[cfg(feature = "runtime")]
pub mod host;
#[cfg(feature = "runtime")]
pub mod invoke;
#[cfg(feature = "runtime")]
pub mod json_util;
#[cfg(feature = "runtime")]
pub mod registry;
#[cfg(feature = "runtime")]
pub mod session;
#[cfg(feature = "runtime")]
pub mod setup;
#[cfg(feature = "runtime")]
pub mod strings;
#[cfg(feature = "runtime")]
pub mod ui;

#[cfg(feature = "stub-gen")]
pub mod stub_gen;

#[cfg(feature = "runtime")]
pub use host::{
    resolve_intent_type, Host, HostApiEntry, IntentHandler, IntentOutcome, PermissionGate,
    PermissionUse, SessionCleanupFn, SessionGrants, SessionPrepareFn,
};
#[cfg(feature = "runtime")]
pub use registry::{
    HostApiPermission, PluginGrants, PluginManifest, PluginModule, PluginPermissions,
    get_modules, get_plugin, get_plugin_sources_json, get_script, get_strings, list_plugins,
    normalize_host_permissions, plugin_has_capability, register_plugin, register_plugin_strings,
    register_plugin_with_strings, resolve_session_grants, validate_host_api_ids,
};
#[cfg(feature = "runtime")]
pub use strings::PluginStringBundle;
#[cfg(feature = "runtime")]
pub use actions::{
    ACTION_EVENT_TYPE, begin_frame as action_begin_frame, callback_to_json,
    commit_frame as action_commit_frame, discard_frame as action_discard_frame,
    ensure_registry as action_ensure_registry, install_ui_helpers as action_install_ui_helpers,
    try_invoke_action,
};
#[cfg(feature = "runtime")]
pub use session::{
    call_plugin, clear_session_hooks, plugin_on_event, push_session_cleanup,
    push_session_prepare, render_plugin, set_session_cleanup, set_session_prepare, start_plugin,
    start_plugin_with_modules, start_plugin_with_modules_locale, start_registered_plugin,
    start_registered_plugin_locale, start_registered_plugin_with_grants,
    start_registered_plugin_with_grants_locale, stop_plugin, session_lua, PluginResponse,
};
#[cfg(all(feature = "runtime", feature = "debug-runtime"))]
pub use session::{
    debug_continue_round, debug_step_into_round, debug_step_out_round, debug_step_over_round,
    render_plugin_await_debug,
};
#[cfg(feature = "debug-runtime")]
pub use debug::{
    attach as debug_attach, cancel_waiter as debug_cancel_waiter,
    clear_breakpoint as debug_clear_breakpoint, complete_waiter as debug_complete_waiter,
    continue_execution as debug_continue, detach as debug_detach, is_attached as debug_is_attached,
    locals as debug_locals, notify_pause as debug_notify_pause, prepare_waiter as debug_prepare_waiter,
    set_breakpoint as debug_set_breakpoint, set_pause_listener as debug_set_pause_listener,
    stack as debug_stack, step_into as debug_step_into, step_out as debug_step_out,
    step_over as debug_step_over, ContinueResult as DebugContinueResult, DebugPauseInfo,
    LocalValue as DebugLocalValue, PauseKind as DebugPauseKind, StackFrame as DebugStackFrame,
};
#[cfg(feature = "runtime")]
pub use setup::{SetupOptions, setup};
#[cfg(feature = "runtime")]
pub use ui::{UiSetupFn, set_ui_setup};
#[cfg(feature = "runtime")]
pub use diagnostic::install_diagnostic_hooks;

/// Re-export macros so apps can depend on `fluau` alone for `#[host_module]`.
#[cfg(feature = "runtime")]
pub use fluau_macros::{host_module, host_userdata, HostType, HostUserData};

/// Re-export runtime deps so generated `lua_engine` (and hosts) can use
/// `fluau::mlua` / `fluau::serde_json` without a separate Cargo entry.
/// Keeps `UiSetupFn` type identity aligned with fluau's `mlua` version.
#[cfg(feature = "runtime")]
pub use mlua;
#[cfg(feature = "runtime")]
pub use serde_json;

#[cfg(feature = "stub-gen")]
pub use stub_gen::{
    emit_host_stubs, emit_luau, generate_luau_stubs, parse_directory, parse_source, HostApiModel,
    ParseError,
};
