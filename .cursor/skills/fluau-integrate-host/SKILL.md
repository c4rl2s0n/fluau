---
name: fluau-integrate-host
description: >-
  Use when embedding fluau in an existing Flutter–Rust bridge app: bootstrap,
  bind LuaPluginBridge, register packages, and wire LuaPlugin.
---

# Integrate fluau into a host

## Guidelines

* Always start from an **existing** FRB (or equivalent) app. Do not scaffold FRB from zero here.
* Call `fluau::setup(SetupOptions { ... })` **once from Rust** at process start (before plugin sessions). It is **not** FRB-exported — Dart never calls `setup()`. Typical pattern: `#[frb(init)]` hook → `ensure_runtime()` → `setup(...)`, which FRB runs during `RustLib.init()`.
* **HostAPIs vs UI stay separable.** After codegen, register the UI catalog with **one line** in the same `#[frb(init)]`: `let _ = crate::lua_engine::register_ui_catalog();`. Or pass `ui_setup: Some(crate::lua_engine::setup_lua_api)` inside `setup` and skip that line. `setup` clears UI first — if `ui_setup` is `None`, call `register_ui_catalog` **after** `setup`. **Without registration, Lua gets an empty `ui` table.**
* `dart run fluau:bootstrap` **rewrites** `lib/fluau/fluau_bridge.g.dart` and migrates the Rust FRB façade when new exports are required (via `dart.lua_root`; do not hand-edit the `.g.dart`). Then `flutter_rust_bridge_codegen generate`. Import `package:<pubspec.name>/fluau/fluau_bridge.g.dart`. Always `LuaPluginBridge.bind(FrbLuaPluginBridge())` after `RustLib.init()`. **Never** `bind(LuaPluginBridge.instance)` — that throws `StateError`.
* Always pass a host-owned `buildWidget` into `LuaPlugin` / `LuaPluginView` — fluau ships **no** default UI catalog; import `lib/fluau/widget_serializers.g.dart` and use generated `LuaWidgetRegistry.buildFromMap`.
* Prefer `PluginPermissionController` (optional `PluginGrantStore`) + widgets-only `showGrantSheet` / custom UI before starting `LuaPlugin` with explicit `grants`.
* Wrap the app (e.g. `MaterialApp.builder`) in `Fluau(strings:, locale:)` for grant chrome copy and plugin ARB locale.
* Use `dart run fluau:bootstrap` to stamp glue (`fluau.yaml` optional): FRB façade, Dart adapter, `build.rs` + stub-gen build-dep. Re-run after upgrading fluau. Then `flutter_rust_bridge_codegen generate` when FRB APIs change.
* Host stubs: `fluau::emit_host_stubs()` in `build.rs` → `host.d.luau`. UI stubs: `fluau_codegen` → `ui.d.luau`.
* Version pairing: Dart `fluau: ^0.1.14` + crates `fluau = "0.1"` (crates.io **0.1.2+** re-exports `fluau::mlua` / `fluau::serde_json` for generated `lua_engine` and HostAPI macros) — patch numbers need not match. Prefer those re-exports; do not add a direct `mlua` dependency for HostAPIs.

Docs: [Integration](https://github.com/c4rl2s0n/fluau/blob/main/docs/host/INTEGRATION.md),
[fluau.yaml](https://github.com/c4rl2s0n/fluau/blob/main/docs/host/FLUAU_YAML.md),
[UI catalog](https://github.com/c4rl2s0n/fluau/blob/main/docs/host/UI_CATALOG.md),
[Plugin permissions](https://github.com/c4rl2s0n/fluau/blob/main/docs/host/PLUGIN_PERMISSIONS.md).

## Examples

### #[frb(init)] — UI one-liner (after setup with ui_setup: None)

```rust
#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
    // ... fluau::setup(SetupOptions { ui_setup: None, host_apis: ..., ... }) ...
    let _ = crate::lua_engine::register_ui_catalog();
}
```

### Rust runtime setup with UI inside setup

```rust
// Called from #[frb(init)] during RustLib.init(), or an equivalent Once guard.
fluau::setup(SetupOptions {
    host_apis: vec![/* host_db_api_entry().intent(...).constraint(...) */],
    ui_setup: Some(crate::lua_engine::setup_lua_api),
})?;
```

### Bootstrap and bind

```bash
dart run fluau:bootstrap
flutter_rust_bridge_codegen generate
```

```dart
import 'package:fluau/fluau.dart';
import 'package:my_app/fluau/fluau_bridge.g.dart'; // stamped by fluau:bootstrap

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init(); // runs #[frb(init)] → fluau::setup on the Rust side
  LuaPluginBridge.bind(FrbLuaPluginBridge()); // never bind(LuaPluginBridge.instance)
  await PluginRegistryLoader.registerPackages(const [
    'assets/plugins/my_plugin',
  ]);
  runApp(const MyApp());
}
```

### Render a registered plugin

```dart
LuaPlugin(
  pluginId: 'my-plugin',
  grants: activeGrants,
  buildWidget: MyWidgetRegistry.buildFromMap,
  onProvideResult: (result) { /* ... */ },
);
```
