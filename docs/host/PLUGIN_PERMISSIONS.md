# Plugin permissions (host persistence)

The **manifest** is the plugin’s request. The **user decision** is what the host
persists and passes into session start. Required host APIs must be allowed to
run; optional APIs may be denied (those modules are omitted from `host` —
feature-detect in Lua with `if host.log then … end`).

## `PluginPermissionController`

Prefer the controller for host orchestration. It owns resolve/apply/clear and
an optional [`PluginGrantStore`](#shipped-helpers):

```dart
final permissions = PluginPermissionController(
  store: JsonFilePluginGrantStore('/path/to/grants.json'),
);

// Default widgets-only sheet (no Material/Cupertino localizations):
final grants = await permissions.showGrantSheet(context, manifest);

// Or custom UI:
if (await permissions.needsPrompt(manifest)) {
  // ... your widgets ...
  await permissions.applySelection(
    manifest: manifest,
    selectedHostApis: selected,
  );
}

LuaPlugin(
  pluginId: manifest.id,
  grants: permissions.grantsFor(manifest.id), // or the returned DTO
  buildWidget: ...,
);
```

`showPluginGrantSheet` / `PluginGrantSheet` only collect a decision — they do
**not** write the store. `showGrantSheet` on the controller wires the default
sheet through `resolve`. The sheet is **widgets-only** (Navigator route) and
reads copy from [`FluauStrings`](#fluaustrings--fluau) via an ancestor
[`Fluau`](#fluaustrings--fluau) when present.

`LuaPlugin` with `grants: null` still means “grant all **requested** APIs”
(demo shortcut). Production hosts should pass explicit grants from the
controller.

## FluauStrings / Fluau

Host chrome (grant sheet title/buttons, plugin view error prefix) uses
`FluauStrings` — not plugin ARB:

```dart
MaterialApp(
  builder: (context, child) => Fluau(
    locale: Localizations.localeOf(context),
    strings: FluauStrings.en.copyWith(
      hostApiLabels: {'log': 'Write diagnostic logs'},
    ),
    child: child!,
  ),
  // ...
);
```

Grant row titles resolve as `hostApiLabels[id]` → registry `summary` →
`host.$id`. Plugin UI copy is separate — see
[plugin/STRINGS.md](../plugin/STRINGS.md).

## Shipped helpers

| Implementation | Use |
|----------------|-----|
| `MemoryPluginGrantStore` | Tests and ephemeral demos (lost on process exit); default if `store` omitted |
| `JsonFilePluginGrantStore` | Simple file map; inject a path from the app |

`PluginGrantStore` is the swappable persistence API:

- `read(pluginId)`
- `write(grants)`
- `clear(pluginId)`

## Custom store

Implement `PluginGrantStore` and pass it into `PluginPermissionController`.
Typical production choices: secure storage, per-user database, or synced
preferences.

`StoredPluginGrants.covers(manifest)` checks version, required APIs, and
constraint fingerprints so a prompt can be skipped when nothing material changed.

## Session errors

Ungranted HostAPIs are omitted from Lua `host`. Indexing them is a normal Lua
runtime error. Soft session failures return `[plugin_id] op: …` (mlua message
and traceback when available) to Dart; prefer fixing the script or grants
rather than relying on process abort diagnostics.

For how plugins *declare* permissions, see
[plugin/PERMISSIONS.md](../plugin/PERMISSIONS.md).
