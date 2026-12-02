# When to regenerate

| Change | Command |
|--------|---------|
| UI catalog and/or `@LuaCapability` | `./tool/generate.sh` or `dart run fluau_codegen` from the app root (`ui.d.luau`) |
| HostAPI Rust traits | `cargo build` / `flutter run` via `fluau::emit_host_stubs()` in `build.rs` (`host.d.luau`) |
| FRB-exposed Rust API | `dart run fluau:bootstrap` (may migrate Rust façade), then `flutter_rust_bridge_codegen generate` |
| Stamped FRB façade / Dart adapter / `build.rs` | `dart run fluau:bootstrap` after upgrading fluau — always rewrites `fluau_bridge.g.dart`; migrates missing Rust FRB exports into the existing façade; then regenerate FRB |

### Default: generate everything

Paths come from [`fluau.yaml`](../host/FLUAU_YAML.md) (optional) with built-in
defaults. From the Flutter app root:

```bash
dart run fluau_codegen
```

Writes `dart.lua_root/widget_serializers.g.dart` (default `lib/fluau/`),
self-contained `lua_engine.rs` (`register_ui_catalog` / `setup_lua_api`),
`ui.d.luau`, capability `*.g.dart` parts, and `capabilities.d.luau`. Also
ensures `pub mod lua_engine;` in `lib.rs`. Generated Rust uses
`fluau::mlua` / `fluau::serde_json` (host needs only `fluau`). Does **not**
overwrite stamped `api/fluau.rs`. Call
`crate::lua_engine::register_ui_catalog()` from `#[frb(init)]` (or pass
`ui_setup` to `fluau::setup`).

### Selective / overrides

```bash
dart run fluau_codegen --widgets
dart run fluau_codegen --capabilities
dart run fluau_codegen --input lib --rust-out rust/src   # CLI overrides yaml
```

Optional freshness gate: `./tool/check_generated.sh`.

Hand-maintained: `example/assets/plugins/_types/plugin.d.luau`.
