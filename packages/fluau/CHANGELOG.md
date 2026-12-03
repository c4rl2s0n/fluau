## 0.1.24

- `PluginRegistrar` / `LuaPluginBridgeRegistrar` for IDE/tooling injection.
- `IdeHostDebugBinder` in `package:fluau/debug.dart` (host ↔ debug pause/resume).
- Asset loader rejects `assets/` paths outside the plugin package directory.
- Security program docs under `docs/security/` (monorepo).

## 0.1.23

- Optional debugger (`package:fluau/debug.dart`): `FluauDebugController` +
  `getPluginSources` (UI is host/example-owned).
- Bridge: `debugAttach` / continue / step / breakpoints / stack / locals;
  `PluginResponseDto.debugPauseJson` when a round pauses; pause stream +
  async render-await-debug; finished continue applies via `applyResponse`.
- Bootstrap template stamps debug FRB façade methods and `debug_pause_json`.
- Docs: [host/DEBUGGER.md](https://github.com/c4rl2s0n/fluau/blob/main/docs/host/DEBUGGER.md).
- Align with crates.io `fluau` 0.1.9 (`debug-runtime`).

## 0.1.22

- Bootstrap console output: explicit per-step outcomes (kept / unchanged /
  migrated / rewritten), end-of-run Summary, and Next steps that require
  FRB generate only when the Rust façade was created or migrated.
- Fix unused local in bootstrap (`_rustFnBodyStart`).

## 0.1.21

- Bootstrap **migrates** existing Rust FRB façades: injects
  `register_plugin_strings` / `start_registered_plugin_locale` /
  `start_registered_plugin_with_grants_locale` when missing (preserves
  host `ensure()`). Template updated for greenfield stamps.
- Upgrade path: `dart run fluau:bootstrap` →
  `flutter_rust_bridge_codegen generate` (or `bootstrap --generate-frb`).

## 0.1.20

- Bootstrap **always overwrites** `fluau_bridge.g.dart` (generated — do not
  hand-edit). Re-run after upgrading so the adapter matches `LuaPluginBridge`.
- Docs: HostAPI `summary` vs `hostApiLabels`; plugin STRINGS boundary; links
  from Getting started / Integration / README.

## 0.1.19

- Host chrome: `FluauStrings` + `Fluau` scope; widgets-only grant sheet
  (Navigator route, no Material/Cupertino) and plugin view spinner/error.
- Plugin ARB i18n: load `strings/` or `l10n/*.arb`, inject Lua `strings`
  (plain props + MessageFormat callables); optional `locales` in plugin.yaml.
- Bridge: `registerPluginStrings`, locale on `startRegisteredPlugin*`.
- Align with crates.io `fluau` 0.1.8.

## 0.1.18

- Add `PluginPermissionController` (optional `PluginGrantStore`) for resolve /
  apply / clear; `PluginGrantSheet` + `showGrantSheet` Theme-styled default UI.
- Align with crates.io `fluau` 0.1.7 (richer session error strings).

## 0.1.17

- Bootstrap stamps `build.rs` (`fluau::emit_host_stubs()`) and a stub-gen
  `[build-dependencies]` line; injects into existing `fn main` when safe.
- Bootstrap migrates stale `HostApiInfo.path` / `path: i.path` from existing
  façades and Dart adapters. Re-run after upgrading fluau.
- Align with crates.io `fluau` 0.1.5.

## 0.1.16

- **Breaking:** `HostApiInfoDto` drops `path` (id is grant key and Lua path).
- Align with crates.io `fluau` 0.1.4 / `host_*_api_entry()` HostAPI registration.

## 0.1.15

- Skills/docs: `SetupOptions` is `host_apis` + `ui_setup`; intents, constraint
  checkers, and session hooks live on `HostApiEntry` (crates.io `fluau` 0.1.3).
- Prefer `fluau::mlua` only — HostAPI macros no longer require a direct `mlua` dep.

## 0.1.14

- Add `LuaEventPayload` typedef and `PluginEventScope.luaEventHandler` for
  catalog callback props.
- Docs: Lua function callbacks / reserved `action` events; form `flush_state`.
- Align with `fluau_codegen` 0.1.11 and crates.io `fluau` 0.1.2.

## 0.1.13

- Add `@LuaEnum` for host-owned enums (`enums.Name.member` in Lua).
- Align with `fluau_codegen` 0.1.10.

## 0.1.12

- Docs: generated `lua_engine` uses `fluau::mlua` / `fluau::serde_json` only
  (Rust crate re-exports). Align with `fluau_codegen` 0.1.9.

## 0.1.11

- Docs/skills: dotted `@LuaWidget` names → nested `ui.layout.column`.
- Align with `fluau_codegen` 0.1.8.

## 0.1.10

- Docs/skills: HostAPI vs UI split; Lua→JSON→Widget path; required
  `register_ui_catalog()` one-liner (or `ui_setup` in `fluau::setup`).
- Align with `fluau_codegen` 0.1.7.

## 0.1.9

- **Breaking:** remove `LuaWidgetInterface`. Catalog entries are Flutter
  `Widget`s (`@LuaWidget` on `StatelessWidget` / etc.). `LuaEmptyWidget` is a
  `StatelessWidget`.
- Align with `fluau_codegen` 0.1.6.

## 0.1.8

- Docs/skills: `dart.lua_root` standalone serializers; constructor-param Lua API
  (multi-ctor auto names; optional from nullability/defaults).
- Annotation docs updated for rename-only param annotations.
- Align with `fluau_codegen` 0.1.3.

## 0.1.7

- `fluau_codegen` reads paths from `fluau.yaml` (zero-arg
  `dart run fluau_codegen`). Skills/docs updated for yaml-driven codegen.
- Align with `fluau_codegen` 0.1.2.

## 0.1.6

- Skills/docs: single `fluau_codegen` CLI (default generate-all; no
  `build_runner` for fluau), install snippet, empty-`ui` warning, Frb adapter
  path / bind anti-pattern, bootstrap event, Dart↔crates version pairing, and
  an end-to-end host checklist.
- Align with `fluau_codegen` 0.1.1 (CLI-only; drops `build` ^4 conflict with
  modern `build_runner`).

## 0.1.5

- Agent skills and host/plugin docs now include the Lua entrypoint contract, a
  minimal plugin example, `fluau_codegen` flags/outputs, Rust `setup()` call-site
  story, and correct `LuaPluginBridge.bind` semantics.

## 0.1.4

- Bootstrap infers `frb_plugin_import` from `pubspec.yaml` and defaults the Rust
  façade to `src/api/fluau.rs`.
- Registers `pub mod <stem>;` in `api/mod.rs` and adds `fluau = "0.1"` to
  `Cargo.toml` when missing.

## 0.1.3

- `fluau.yaml` is optional for `dart run fluau:bootstrap` (built-in defaults when
  missing); warn when `frb_plugin_import` is still the placeholder.
- Document the config starter in Getting Started and `docs/host/FLUAU_YAML.md`.

## 0.1.2

- Ship Agent Skills under `skills/` for consumers (`dart run skills@ get`).
- Cover getting started, host integration, plugins, permissions, UI catalog,
  capabilities, and regen workflows.

## 0.1.1

- Document crates.io `fluau` / `fluau_macros` and pub.dev `fluau_codegen` as the
  supported dependency story (replacing git/path `lua_plugin_core` wording).
- Bootstrap templates and host docs align with the renamed Rust crates.

## 0.1.0

- Initial public release as **fluau**.
- Dart tools: `LuaPluginBridge`, permission store (`PluginGrantStore`), YAML
  package loader, `@LuaWidget` / `@LuaCapability` annotations, session host helpers.
- `dart run fluau:bootstrap` stamps FRB façade + Dart bridge adapter from `fluau.yaml`.
- Host owns the UI catalog; the package does not ship default widgets.
- Requires an existing Flutter–Rust bridge (e.g. flutter_rust_bridge) and the
  Rust runtime crate.
