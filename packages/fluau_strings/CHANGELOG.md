# Changelog

## 0.1.1

- Reject unsafe ARB message / placeholder identifiers in stub emission.
- Jail `--out` / `--arb-dir` under the plugin root; locale must be a bare stem.
- Export `resolvePathUnderPluginRoot` / `isSafeLuauIdent`.

## 0.1.0

- Initial `fluau_strings stubs` CLI: ARB → `_types/strings.d.luau` with
  convention defaults (`strings/` / `l10n/`, `locales.default`, commit stubs).
