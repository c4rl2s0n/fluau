//! Example HostAPIs and intent handlers (app-owned (not part of the fluau crate)).

pub mod crypto;
pub mod crypto_api;
pub mod db;
pub mod db_api;
pub mod http;
pub mod http_api;
pub mod http_client;
pub mod log_api;
pub mod types;

use fluau::mlua::{Lua, Result as LuaResult, Table};
use fluau::{
    setup, Host, HostApiEntry, IntentOutcome, PermissionGate, PermissionUse, SessionGrants,
    SetupOptions,
};
use serde_json::{json, Value};
use std::sync::Once;

use crypto_api::{HostCrypto, HOSTCRYPTO_PERMISSION_ID, HOSTCRYPTO_SUMMARY};
use db_api::{HostDb, HOSTDB_PERMISSION_ID, HOSTDB_SUMMARY};
use http_api::{HostHttp, HOSTHTTP_PERMISSION_ID, HOSTHTTP_SUMMARY};
use log_api::{HostLog, HOSTLOG_PERMISSION_ID, HOSTLOG_SUMMARY};

static INIT: Once = Once::new();

fn install_db(root: &Table, host: Host, lua: &Lua) -> LuaResult<()> {
    HostDb::install_into(root, host, lua)
}
fn install_http(root: &Table, host: Host, lua: &Lua) -> LuaResult<()> {
    HostHttp::install_into(root, host, lua)
}
fn install_crypto(root: &Table, host: Host, lua: &Lua) -> LuaResult<()> {
    HostCrypto::install_into(root, host, lua)
}
fn install_log(root: &Table, host: Host, lua: &Lua) -> LuaResult<()> {
    HostLog::install_into(root, host, lua)
}

fn http_domain_checker(constraints: &Value, ctx: &Value) -> Result<(), String> {
    let url = ctx.get("url").and_then(|u| u.as_str()).unwrap_or("");
    let domains = constraints
        .get("domains")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|x| x.as_str().map(|s| s.to_string()))
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();
    if domains.is_empty() {
        return Err("permission denied: http granted but domains allowlist is empty".into());
    }
    if http::host_allowed(url, &domains) {
        Ok(())
    } else {
        Err(format!(
            "host not allowed by plugin http domains: {}",
            http::host_of(url).unwrap_or_else(|| url.to_string())
        ))
    }
}

fn intent_http(plugin_id: &str, intent: &Value) -> Result<Option<IntentOutcome>, String> {
    let request_id = intent.get("requestId").cloned().unwrap_or(Value::Null);
    let method = intent
        .get("method")
        .and_then(|v| v.as_str())
        .unwrap_or("GET");
    let url = intent.get("url").and_then(|v| v.as_str()).unwrap_or("");
    PermissionGate::require_with(
        plugin_id,
        "http",
        &PermissionUse::Context(json!({ "url": url })),
    )?;
    let body = intent.get("body");
    let headers = intent.get("headers");
    let response = http_client::with_client(plugin_id, |client| {
        let mut opts = json!({
            "method": method,
            "url": url,
        });
        if let Some(b) = body {
            opts.as_object_mut()
                .unwrap()
                .insert("body".into(), b.clone());
        }
        if let Some(h) = headers {
            opts.as_object_mut()
                .unwrap()
                .insert("headers".into(), h.clone());
        }
        let mut response = client.request_unchecked(&opts);
        if let Value::Object(ref mut map) = response {
            map.insert("type".into(), json!("http"));
            map.insert("requestId".into(), request_id.clone());
        }
        response
    })?;
    Ok(Some(IntentOutcome::HostResult(response)))
}

fn intent_db_set(plugin_id: &str, intent: &Value) -> Result<Option<IntentOutcome>, String> {
    PermissionGate::require(plugin_id, "db")?;
    let key = intent.get("key").and_then(|v| v.as_str()).unwrap_or("");
    let value = intent
        .get("value")
        .map(|v| match v {
            Value::String(s) => s.clone(),
            other => other.to_string(),
        })
        .unwrap_or_default();
    db::set(plugin_id, key, &value)?;
    Ok(Some(IntentOutcome::HostResult(json!({
        "type": "db.set",
        "requestId": intent.get("requestId"),
        "ok": true
    }))))
}

fn intent_db_get(plugin_id: &str, intent: &Value) -> Result<Option<IntentOutcome>, String> {
    PermissionGate::require(plugin_id, "db")?;
    let key = intent.get("key").and_then(|v| v.as_str()).unwrap_or("");
    let value = db::get(plugin_id, key)?;
    Ok(Some(IntentOutcome::HostResult(json!({
        "type": "db.get",
        "requestId": intent.get("requestId"),
        "key": key,
        "value": value
    }))))
}

fn prepare_http(plugin_id: &str, grants: &SessionGrants) -> Result<(), String> {
    let http_domains = grants
        .host
        .get("http")
        .and_then(|c| c.get("domains"))
        .and_then(|d| d.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|x| x.as_str().map(|s| s.to_string()))
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();
    http_client::configure(plugin_id, http_domains)
}

fn cleanup_http(plugin_id: &str) {
    http_client::clear_client(plugin_id);
}

/// Register demo HostAPIs, intents, HTTP checker, UI catalog, and session hooks.
pub fn setup_example_runtime() -> Result<(), String> {
    setup(SetupOptions {
        host_apis: vec![
            HostApiEntry::new(
                HOSTDB_PERMISSION_ID,
                HOSTDB_PERMISSION_ID,
                HOSTDB_SUMMARY,
                install_db,
            )
            .intent("set", intent_db_set)
            .intent("get", intent_db_get),
            HostApiEntry::new(
                HOSTHTTP_PERMISSION_ID,
                HOSTHTTP_PERMISSION_ID,
                HOSTHTTP_SUMMARY,
                install_http,
            )
            .constraint(http_domain_checker)
            .root_intent(intent_http)
            .prepare(prepare_http)
            .cleanup(cleanup_http),
            HostApiEntry::new(
                HOSTCRYPTO_PERMISSION_ID,
                HOSTCRYPTO_PERMISSION_ID,
                HOSTCRYPTO_SUMMARY,
                install_crypto,
            ),
            HostApiEntry::new(
                HOSTLOG_PERMISSION_ID,
                HOSTLOG_PERMISSION_ID,
                HOSTLOG_SUMMARY,
                install_log,
            ),
        ],
        ui_setup: Some(crate::lua_engine::setup_lua_api),
    })
}

/// Idempotent setup for FRB init / tests.
pub fn ensure_runtime() {
    INIT.call_once(|| {
        if let Err(e) = setup_example_runtime() {
            eprintln!("lua_plugin demo setup failed: {e}");
        }
    });
}
