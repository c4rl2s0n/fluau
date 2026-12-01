//! Dynamic host API registry: apps register modules at setup; core ships none.

use lazy_static::lazy_static;
use mlua::{Lua, Result as LuaResult, Table};
use std::sync::Mutex;

use super::facade::Host;
use super::permissions::ConstraintChecker;
use super::{IntentHandler, SessionCleanupFn, SessionPrepareFn};

/// Description of a host module available to plugins.
///
/// Intent handlers are registered with **sub-ids** only; [`crate::setup`] prefixes
/// them with [`HostApiEntry::id`] (`"set"` → `"db.set"`, `""` → `"db"`).
#[derive(Clone)]
pub struct HostApiEntry {
    pub id: String,
    pub path: String,
    pub summary: String,
    pub install: fn(&Table, Host, &Lua) -> LuaResult<()>,
    pub constraint_checker: Option<ConstraintChecker>,
    /// Intent sub-ids paired with handlers (not yet prefixed with `id`).
    pub intent_handlers: Vec<(String, IntentHandler)>,
    pub prepare: Option<SessionPrepareFn>,
    pub cleanup: Option<SessionCleanupFn>,
}

impl HostApiEntry {
    /// Build a minimal entry (install only). Chain builder methods for extras.
    pub fn new(
        id: impl Into<String>,
        path: impl Into<String>,
        summary: impl Into<String>,
        install: fn(&Table, Host, &Lua) -> LuaResult<()>,
    ) -> Self {
        Self {
            id: id.into(),
            path: path.into(),
            summary: summary.into(),
            install,
            constraint_checker: None,
            intent_handlers: Vec::new(),
            prepare: None,
            cleanup: None,
        }
    }

    /// Attach a constraint checker for this API id (used with `PermissionUse::Context`).
    pub fn constraint(mut self, checker: ConstraintChecker) -> Self {
        self.constraint_checker = Some(checker);
        self
    }

    /// Register an intent handler by **sub-id**.
    ///
    /// - Non-empty `sub` → dispatch type `{id}.{sub}` (e.g. `"set"` → `"db.set"`)
    /// - Empty `sub` → dispatch type equals `id` (e.g. `"http"`)
    ///
    /// Sub-ids must not contain `.`. Duplicates are rejected in [`crate::setup`].
    pub fn intent(mut self, sub: impl Into<String>, handler: IntentHandler) -> Self {
        self.intent_handlers.push((sub.into(), handler));
        self
    }

    /// Intent whose dispatch type is exactly this entry's `id` (same as `.intent("", …)`).
    pub fn root_intent(self, handler: IntentHandler) -> Self {
        self.intent("", handler)
    }

    /// Per-session prepare hook (runs after grants bind, before the Lua VM is created).
    pub fn prepare(mut self, f: SessionPrepareFn) -> Self {
        self.prepare = Some(f);
        self
    }

    /// Per-session cleanup hook (runs when the plugin session stops).
    pub fn cleanup(mut self, f: SessionCleanupFn) -> Self {
        self.cleanup = Some(f);
        self
    }
}

/// Resolve an intent sub-id to the full dispatch type for `api_id`.
pub fn resolve_intent_type(api_id: &str, sub: &str) -> Result<String, String> {
    if sub.contains('.') {
        return Err(format!(
            "intent sub-id must not contain '.': '{sub}' (api '{api_id}')"
        ));
    }
    if sub.is_empty() {
        Ok(api_id.to_string())
    } else {
        Ok(format!("{api_id}.{sub}"))
    }
}

lazy_static! {
    static ref REGISTRY: Mutex<Vec<HostApiEntry>> = Mutex::new(Vec::new());
}

/// Replace all registered host APIs (call from app `setup`).
pub fn set_host_apis(entries: Vec<HostApiEntry>) -> Result<(), String> {
    let mut reg = REGISTRY.lock().map_err(|e| e.to_string())?;
    *reg = entries;
    Ok(())
}

pub fn register_host_api(entry: HostApiEntry) -> Result<(), String> {
    let mut reg = REGISTRY.lock().map_err(|e| e.to_string())?;
    if reg.iter().any(|e| e.id == entry.id) {
        reg.retain(|e| e.id != entry.id);
    }
    reg.push(entry);
    Ok(())
}

pub fn clear_host_apis() {
    if let Ok(mut reg) = REGISTRY.lock() {
        reg.clear();
    }
}

pub fn list_host_apis() -> Vec<HostApiEntry> {
    REGISTRY
        .lock()
        .map(|r| r.clone())
        .unwrap_or_default()
}

pub fn known_api_ids() -> Vec<String> {
    list_host_apis().into_iter().map(|e| e.id).collect()
}

/// Install every granted registered module onto `host` root.
pub fn inject_granted(lua: &Lua, host: Host, granted_apis: &[String]) -> LuaResult<()> {
    let root = lua.create_table()?;
    let entries = list_host_apis();
    for entry in &entries {
        if granted_apis.iter().any(|g| g == &entry.id) {
            (entry.install)(&root, host.clone(), lua)?;
        }
    }
    lua.globals().set("host", root)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolve_intent_prefixes_and_root() {
        assert_eq!(resolve_intent_type("db", "set").unwrap(), "db.set");
        assert_eq!(resolve_intent_type("http", "").unwrap(), "http");
    }

    #[test]
    fn resolve_intent_rejects_dotted_sub() {
        assert!(resolve_intent_type("db", "a.b").is_err());
    }
}
