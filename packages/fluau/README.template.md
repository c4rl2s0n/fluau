# fluau

Sandboxed **Luau** plugins for Flutter. Plugins draw from a **host-owned** UI
catalog, talk to the app through gated host services, and can expose typed
capabilities back to Dart.

Full monorepo docs (example walkthrough, architecture): see the
[repository Getting started](https://github.com/c4rl2s0n/fluau/blob/main/docs/GETTING_STARTED.md).

{{include:docs/GETTING_STARTED.md#prerequisite}}

## Install

```yaml
dependencies:
  fluau: ^0.1.23
```

Also depend on the Rust crate [`fluau`](https://crates.io/crates/fluau)
(default features for runtime; bootstrap stamps `stub-gen` build-dep + `build.rs`). Use
[`fluau_codegen`](https://pub.dev/packages/fluau_codegen) to regenerate UI/capability
bindings.

### Agent skills

After depending on `fluau`, install the packaged Agent Skills into your app:

```bash
dart run skills@ get
```

Use `--all` to pull skills from every dependency that ships them. Skills land under
`.agents/skills/` (for example `fluau-getting-started`, `fluau-integrate-host`).

{{include:docs/host/INTEGRATION.md#bootstrap-bind}}

Pass your UI catalog into `LuaPlugin` / `LuaPluginView` via `buildWidget` — this
package does **not** ship default widgets. See
[fluau.yaml](https://github.com/c4rl2s0n/fluau/blob/main/docs/host/FLUAU_YAML.md),
[UI catalog](https://github.com/c4rl2s0n/fluau/blob/main/docs/host/UI_CATALOG.md),
[plugin permissions](https://github.com/c4rl2s0n/fluau/blob/main/docs/host/PLUGIN_PERMISSIONS.md)
(`Fluau` / HostAPI labels),
[plugin strings](https://github.com/c4rl2s0n/fluau/blob/main/docs/plugin/STRINGS.md)
(ARB → Lua `strings`), and
[plugin debugger](https://github.com/c4rl2s0n/fluau/blob/main/docs/host/DEBUGGER.md)
(`debug-runtime`). After upgrading: `dart run fluau:bootstrap` (rewrites
`fluau_bridge.g.dart`, migrates the Rust FRB façade), then
`flutter_rust_bridge_codegen generate`.

## What this package provides

- `LuaPluginBridge` + `dart run fluau:bootstrap`
- Package YAML loader, `PluginPermissionController`, widgets-only grant sheet,
  `Fluau` / `FluauStrings`, plugin ARB `strings`, `PluginGrantStore`
- Annotations (`@LuaWidget`, `@LuaCapability`, …) and session host widgets
- `@LuaWidget` annotations — host owns the Flutter Widget catalog

## License

MIT
