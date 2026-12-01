//! One-shot process setup for the Luau plugin runtime.

use crate::diagnostic;
use crate::host::{self, api_registry, api_registry::HostApiEntry};
use crate::session;
use crate::ui::{self, UiSetupFn};
use std::collections::HashSet;

/// Options for [`setup`].
///
/// Host-related concerns (intents, constraint checkers, session hooks) live on
/// each [`HostApiEntry`]. Only the UI catalog stays process-level here.
#[derive(Default)]
pub struct SetupOptions {
    pub host_apis: Vec<HostApiEntry>,
    pub ui_setup: Option<UiSetupFn>,
}

/// Configure the runtime: register HostApis (and their intents/checkers/hooks) plus UI catalog.
///
/// Call once at process start from the app (before starting plugin sessions).
/// Also installs the process terminate hook so escaped Luau C++ exceptions print
/// `what()` (and the current plugin/op) instead of only the type name.
///
/// Fails loud on duplicate API ids or resolved intent types.
pub fn setup(opts: SetupOptions) -> Result<(), String> {
    diagnostic::install_diagnostic_hooks();

    host::api_registry::clear_host_apis();
    host::clear_intent_handlers();
    host::PermissionGate::clear_constraint_checkers();
    session::clear_session_hooks();
    ui::clear_ui_setup();

    let mut seen_api_ids = HashSet::new();
    let mut seen_intent_types = HashSet::new();

    for entry in &opts.host_apis {
        if !seen_api_ids.insert(entry.id.clone()) {
            return Err(format!("duplicate HostApiEntry id: '{}'", entry.id));
        }

        let mut seen_subs = HashSet::new();
        for (sub, handler) in &entry.intent_handlers {
            if !seen_subs.insert(sub.clone()) {
                return Err(format!(
                    "duplicate intent sub-id '{}' on HostApiEntry '{}'",
                    sub, entry.id
                ));
            }
            let full = api_registry::resolve_intent_type(&entry.id, sub)?;
            if !seen_intent_types.insert(full.clone()) {
                return Err(format!(
                    "duplicate intent type '{full}' (from HostApiEntry '{}')",
                    entry.id
                ));
            }
            host::register_intent_handler(&full, *handler)?;
        }

        if let Some(checker) = entry.constraint_checker {
            host::PermissionGate::set_constraint_checker(&entry.id, checker)?;
        }
        if let Some(prepare) = entry.prepare {
            session::push_session_prepare(prepare)?;
        }
        if let Some(cleanup) = entry.cleanup {
            session::push_session_cleanup(cleanup)?;
        }
    }

    host::api_registry::set_host_apis(opts.host_apis)?;

    if let Some(ui) = opts.ui_setup {
        ui::set_ui_setup(ui)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::{Host, IntentOutcome};
    use mlua::{Lua, Result as LuaResult, Table};
    use serde_json::Value;

    fn noop_install(_root: &Table, _host: Host, _lua: &Lua) -> LuaResult<()> {
        Ok(())
    }

    fn noop_intent(_plugin_id: &str, _intent: &Value) -> Result<Option<IntentOutcome>, String> {
        Ok(None)
    }

    #[test]
    fn setup_rejects_duplicate_api_ids() {
        let err = setup(SetupOptions {
            host_apis: vec![
                HostApiEntry::new("db", "db", "a", noop_install),
                HostApiEntry::new("db", "db", "b", noop_install),
            ],
            ui_setup: None,
        })
        .unwrap_err();
        assert!(err.contains("duplicate HostApiEntry id"), "{err}");
    }

    #[test]
    fn setup_rejects_duplicate_intent_subs() {
        let err = setup(SetupOptions {
            host_apis: vec![HostApiEntry::new("db", "db", "db", noop_install)
                .intent("set", noop_intent)
                .intent("set", noop_intent)],
            ui_setup: None,
        })
        .unwrap_err();
        assert!(err.contains("duplicate intent sub-id"), "{err}");
    }

    #[test]
    fn setup_rejects_cross_entry_intent_collision() {
        let err = setup(SetupOptions {
            host_apis: vec![
                HostApiEntry::new("db", "db", "db", noop_install).intent("set", noop_intent),
                // Empty sub on "db.set" would require id "db.set" — use overlapping resolve:
                HostApiEntry::new("db.set", "x", "x", noop_install).root_intent(noop_intent),
            ],
            ui_setup: None,
        })
        .unwrap_err();
        assert!(err.contains("duplicate intent type"), "{err}");
    }

    #[test]
    fn setup_prefixes_intent_subs() {
        setup(SetupOptions {
            host_apis: vec![
                HostApiEntry::new("db", "db", "db", noop_install)
                    .intent("set", noop_intent)
                    .intent("get", noop_intent),
                HostApiEntry::new("http", "http", "http", noop_install).root_intent(noop_intent),
            ],
            ui_setup: None,
        })
        .unwrap();
    }
}
