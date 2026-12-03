# Changelog

## 0.1.9

- Optional `debug-runtime` feature: Luau breakpoints, step-into, stack/locals
  (including upvalues), pause stream + completion waiter, coroutine pause
  returning `debug_pause_json` / finished `PluginResponse` on continue.
- Step-into sets `singlestep` on the paused coroutine thread and advances to
  the next source line.
- Entrypoint invoke seam keeps production on sync `Function::call`.
- Harden Lua→JSON pass-throughs (intents, widgets, capability results): parse,
  validate, re-serialize; reject malformed plugin JSON text.
- Depends on `fluau_macros` 0.1.3 (PermissionGate on every `#[host_module]`
  Lua binding).

## 0.1.8

- Plugin ARB `strings` global: register string bundles, inject before sandbox,
  optional locale on `start_registered_plugin*_locale`. ICU MessageFormat
  subset (named args, plural, select) for parameterized messages.

## 0.1.7

- Richer session errors: `plugin_err` logs `Display` (mlua traceback when
  present) and `Debug` when it differs; public session ops run under a
  best-effort C++ try/catch so escaped `std::exception` can become `Err`
  instead of `std::terminate`.

## 0.1.5

- Add `fluau::emit_host_stubs()` under `stub-gen`: scan crate `src/` (optional
  `rust.host_apis` override), read `stubs.host_d_luau` from `fluau.yaml`, and
  write `host.d.luau` from app `build.rs` in one call.

## 0.1.4

- **Breaking:** Host API identity is a single `id` (grants + Lua path + stubs).
  Drop `HostApiEntry.path` and macro `path`/`permission`. Prefer
  `host_db_api_entry()` from `#[host_module]`. Dotted ids nest in install and
  Luau stubs. `HostApiInfo` / Dart DTO no longer carry `path`.
- Depends on `fluau_macros` 0.1.2.

## 0.1.3

- **Breaking:** `SetupOptions` is now `host_apis` + `ui_setup` only. Intent
  handlers, constraint checkers, and session prepare/cleanup attach to each
  `HostApiEntry` via builder (`.intent` / `.root_intent` / `.constraint` /
  `.prepare` / `.cleanup`). Intent sub-ids are prefixed with the API id at
  setup (`set` → `db.set`); empty sub / `root_intent` registers the bare id.
  Duplicate API ids or resolved intent types fail loud.
- Session prepare/cleanup are ordered fan-out lists (`push_session_*`,
  cleared by `setup`); per-entry hooks replace multiplexing in the app.
- Depends on `fluau_macros` 0.1.1 (`#[host_module]` expands to `fluau::mlua`).

## 0.1.2

- Session-scoped UI action registry: Lua callback props may be functions;
  reserved `{ type = "action", id }` events are auto-dispatched. Staging →
  commit around successful `render()`; `ui.action(fn, extra?)` helper.

## 0.1.1

- Re-export `mlua` and `serde_json` under the `runtime` feature (`fluau::mlua`,
  `fluau::serde_json`) for generated UI catalogs and HostAPIs.
- Richer plugin session errors: `[plugin_id] op: …` with mlua message/traceback,
  script chunk name `@plugin_id`, and `eprintln` logging on soft failures.
- Session APIs no longer hold the sessions mutex across Lua calls.
- `setup` (and first session entry) installs a C++ terminate hook so escaped
  Luau `lua_exception` prints `what()` and the current plugin/op.

## 0.1.0

- Initial crates.io release.
