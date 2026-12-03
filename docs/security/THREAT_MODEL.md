# Threat model

## Assets

- Host device integrity (filesystem outside plugin/workspace roots)
- Host process stability (no native crash / unbounded memory from Analysis/LSP)
- Permission boundary (Luau plugins only call granted host APIs)
- Confidentiality of other plugins’ grants, DB rows, HTTP cookies, debug locals
- Integrity of generated code (codegen/strings must not inject attacker syntax)

## Actors

| Actor | Trust | Notes |
|-------|-------|--------|
| App developer (host) | Trusted | Wires FRB, widget catalog, workspace policy |
| Plugin author / IDE editor / agent | **Untrusted** for package contents once on disk | `plugin.yaml`, Lua, ARB, `_types`, edits, MCP applyEdit |
| Bundled assets at build time | Trusted at ship | Become untrusted after copy into editable workspace |
| Network peers | Untrusted | Via example `http` host API when granted |

## Trust boundaries

```
[editable plugin dir / workspace]
        │
        ├─► fluau_ide disk I/O + YAML/ARB parse
        ├─► EmbeddedLanguageService → FRB ide_lsp → Analysis C ABI
        └─► PluginRegistrar → register/start → mlua sandbox + PermissionGate
                │
                └─► host APIs (log, http, db, …) per grants
```

## Primary sinks

| Sink | Packages | Risk |
|------|----------|------|
| `File` read/write under joined paths | `fluau_ide`, seed, loaders | Path escape, symlink follow |
| `loadYaml` / `jsonDecode` | ide, fluau, strings | Parse bombs, injection into templates |
| `fluau_analysis_*` / `handle_message` | analysis, ide_lsp | Crash, CPU/memory DoS |
| `register_plugin` / `start_*` | fluau Rust/Dart | Eval untrusted Lua; auto-grant if grants null |
| Stub / codegen emit | strings, codegen, stub_gen | Identifier / path injection |
| HTTP / crypto / db (example) | host-example | SSRF, DoS, cross-plugin data |

## Host duties (grants / MCP)

- Starting a plugin with **`grants == null` auto-grants every requested host API**.
  Production hosts must pass an explicit grant snapshot (permission UI / store).
- MCP `applyEdit` → `registerRun` is **full trust**; authenticate the client.
- IDE workspace root path prefs are high-trust (operator-chosen FS root).

## Explicit non-goals (this program)

- Full fuzzing / ASan CI (optional follow-up; note in reports)
- Publishing Analysis crates to crates.io
- Treating the example app as a production security product (still checklist it)
