# fluau_ide

Plugin Luau IDE seams for fluau hosts:

- `DocumentStore` — multi-file buffers, dirty state, apply/replace edits
- `LanguageService` / `EmbeddedLanguageService` — intelligence over an
  **in-process** LSP transport backed by Luau.Analysis (no child `luau-lsp`)
- `WorkspaceFacade` / `IdeSession` — disk workspace, register/run, host+debug bind
- `IdeWorkspaceSeed` — copy caller-supplied asset packages into an empty workspace
- `IdeShell` / `LuauEditor` — `re_editor` chrome with Lua highlight + debug gutter
- `FluauIdeMcpTools` — stable tool names for a future MCP adapter

## Depend

```yaml
dependencies:
  fluau_ide: ^0.1.0
  fluau: ^0.1.24
```

Keep `fluau` / Analysis / `fluau_ide_lsp` on the same release train. The host
supplies `LspMessageTransport` (the example wires FRB → `crates/fluau_ide_lsp`).

## Security

Path containment under the plugin root is enforced for open/save/create.
See the monorepo [docs/security](../../docs/security/README.md) program for
assessments covering Analysis C ABI, plugin text, and grants. Production hosts
should pass explicit plugin grants (null grants auto-approve requested APIs).
