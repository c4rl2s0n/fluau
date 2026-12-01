# Extending HostAPIs

Host services are the privilege boundary. Add one when plugins need an operation
that must not be implementable in pure Luau: networking policy, storage, crypto,
logging sinks, and similar.

## Approach

1. Implement annotated host traits / UserData in the **app** crate (example:
   `example/rust/src/demo_host/`) with `#[host_module(...)]`. Depend on `fluau`
   only — macros and host code use `fluau::mlua` (no direct `mlua` Cargo dep).
2. Register via `fluau::setup(SetupOptions { host_apis: …, ui_setup: … })` —
   core ships an empty registry. Put intents, constraint checkers, and session
   prepare/cleanup on each [`HostApiEntry`](https://docs.rs/fluau) (builder),
   not as parallel lists.
3. Call `PermissionGate::require` / `require_with` on every privileged path.
4. Rebuild — Luau stubs refresh from the app’s `build.rs` (and related codegen),
   not from `fluau.yaml`.

### `HostApiEntry` builder

```rust
use fluau::{setup, HostApiEntry, SetupOptions};
use my_host::db_api::{HostDb, HOSTDB_PERMISSION_ID, HOSTDB_SUMMARY};

fn install_db(root: &fluau::mlua::Table, host: fluau::Host, lua: &fluau::mlua::Lua)
    -> fluau::mlua::Result<()>
{
    HostDb::install_into(root, host, lua)
}

fluau::setup(SetupOptions {
    host_apis: vec![
        HostApiEntry::new(
            HOSTDB_PERMISSION_ID,
            HOSTDB_PERMISSION_ID,
            HOSTDB_SUMMARY,
            install_db,
        )
        .intent("set", intent_db_set)  // registers as "db.set"
        .intent("get", intent_db_get), // registers as "db.get"
        // .constraint(checker)  // keyed by entry id
        // .root_intent(h)       // registers as exactly the entry id
        // .prepare(prep).cleanup(clean)
    ],
    ui_setup: Some(crate::lua_engine::setup_lua_api),
})?;
```

Intent **sub-ids** are prefixed with the entry id at setup (`set` → `db.set`).
An empty sub-id / `root_intent` registers the bare API id. Setup fails loud on
duplicate API ids or resolved intent types. Lua plugins still emit the full
`type` string (`db.set`).

Do **not** put concrete HostAPIs in the core crate. Do **not** change
`LuaPluginBridge` shapes for new surfaces; constraints stay opaque JSON.

Prefer generic host primitives; keep provider-specific protocols in plugin Luau.
