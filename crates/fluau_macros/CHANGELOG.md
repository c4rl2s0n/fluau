# Changelog

## 0.1.3

- `#[host_module]` Lua bindings call `PermissionGate::require` for the module
  id before the trait method (install lives on the generated `*_api_entry`).

## 0.1.2

- `#[host_module(id = "...", summary = "...")]` — drop `path` / `permission`.
- Nested get-or-create install for dotted ids (`data.sql` → `host.data.sql`).
- Generate `host_*_api_entry()` helpers and `*_ID` / `*_SUMMARY` constants.

## 0.1.1

- Generated code paths use `::fluau::mlua::…` so host crates do not need a
  direct `mlua` dependency (`host_module`, `host_userdata`, `HostType`).

## 0.1.0

- Initial crates.io release.
