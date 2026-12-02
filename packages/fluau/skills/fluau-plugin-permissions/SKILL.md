---
name: fluau-plugin-permissions
description: >-
  Use when implementing PluginPermissionController / PluginGrantStore, showing
  the widgets-only grant sheet, FluauStrings, or request vs user permission decisions for fluau
  plugins.
---

# Plugin permissions (host)

## Guidelines

* The **manifest** is the plugin’s request; the **user decision** is what the host persists and passes into session start.
* Required host APIs must be granted to start; optional APIs may be denied — plugins should feature-detect (`if host.log then … end`).
* Prefer `PluginPermissionController` (optional `PluginGrantStore`) for resolve/apply/clear. Do not hard-code persistence inside the session host.
* `MemoryPluginGrantStore` is the controller default (ephemeral). Prefer `JsonFilePluginGrantStore` or a custom secure store for real apps.
* Use `StoredPluginGrants.covers(manifest)` / `controller.tryResolve` to skip re-prompting when version, required APIs, and constraint fingerprints still match.
* Default UI: `permissions.showGrantSheet(context, manifest)` (widgets-only; copy from `Fluau` / `FluauStrings`, including optional `hostApiLabels` by API id). Custom UI: call `applySelection` / `applyStored` after your own widgets.

Docs: [Plugin permissions](https://github.com/c4rl2s0n/fluau/blob/main/docs/host/PLUGIN_PERMISSIONS.md).

## Examples

### Controller + file store

```dart
final permissions = PluginPermissionController(
  store: JsonFilePluginGrantStore(
    '${Directory.systemTemp.path}/my_app_plugin_grants.json',
  ),
);

final grants = await permissions.showGrantSheet(context, manifest);
if (grants != null) {
  // LuaPlugin(grants: grants, ...)
}
```

### Custom prompt

```dart
final grants = await permissions.resolve(
  manifest,
  prompt: (m, previous) async {
    // ... custom UI ...
    return StoredPluginGrants.fromManifestSelection(
      manifest: m,
      selectedHostApis: selected,
    );
  },
);
```
