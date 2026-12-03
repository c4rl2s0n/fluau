# fluau_ide

Plugin Luau IDE seams for fluau hosts:

- `DocumentStore` — multi-file buffers, dirty state, apply/replace edits
- `LanguageService` / `EmbeddedLanguageService` — intelligence over an
  **in-process** LSP transport (no child process)
- `WorkspaceFacade` — open workspace, sync `_types` definition files, register/run
- `IdeShell` / `LuauEditor` — `re_editor` chrome with Lua highlight + debug gutter
- `FluauIdeMcpTools` — stable tool names for a future MCP adapter

Ship as a path package from the fluau monorepo for now (`publish_to: none`).
The example app wires `FrbLspTransport` to `crates/fluau_ide_lsp`.
