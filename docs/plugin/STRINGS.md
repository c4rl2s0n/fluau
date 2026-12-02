# Plugin strings (ARB / i18n)

Plugin UI copy uses **ARB** files and a Lua global named **`strings`** (not Flutter `gen-l10n`).

**Not for HostAPIs.** Grant-sheet labels for `host.log` / `host.http` / … are
host-owned (`FluauStrings.hostApiLabels` + Rust `summary`). See
[host/PLUGIN_PERMISSIONS.md](../host/PLUGIN_PERMISSIONS.md#fluaustrings--fluau).

## Layout

```text
my_plugin/
  plugin.yaml
  main.lua
  strings/           # preferred (fallback: l10n/)
    en.arb
    de.arb
  _types/
    strings.d.luau   # generated stubs — commit these
```

```yaml
# plugin.yaml
locales:
  default: en
  supported: [en, de]
```

List `strings/` under `flutter: assets:` (directory entries are not recursive).

## Lua API

| ARB message | Lua |
|-------------|-----|
| No placeholders | `strings.title` → `string` |
| Has `{name}` / plural / select | `strings.hello({ name = "Ada" })` |

```lua
ui.Text{ text = strings.title }
ui.Text{ text = strings.countLabel({ count = n }) }
```

Patterns are trusted ARB from the plugin package. Pass user-controlled values as **arguments**, never as the pattern. fluau `ui.Text` paints opaque strings (no HTML).

ARB is optional: plugins without `strings/` / `l10n/` simply have no `strings` global.

## Stubs (IDE)

Plugin authors often have no Flutter host pubspec. Use the pure-Dart CLI:

```bash
dart pub global activate fluau_strings
cd path/to/my_plugin
fluau_strings stubs
```

Defaults: `strings/` (or `l10n/`), locale from `locales.default`, output `_types/strings.d.luau`.

## Runtime

1. `PluginRegistryLoader` loads ARB assets with the package and registers a bundle on the Rust registry.
2. Session start resolves locale (`LuaPlugin(locale:)` → `Fluau.locale` → manifest default).
3. Host injects the Lua `strings` table **before** sandbox (plain strings + format callables).
4. Locale is bound at session start; recreate the session to change locale.

Host chrome (grant sheet, loading/error) uses Dart
[`FluauStrings`](../host/PLUGIN_PERMISSIONS.md#fluaustrings--fluau) /
[`Fluau`](../host/INTEGRATION.md), separate from plugin ARB.
