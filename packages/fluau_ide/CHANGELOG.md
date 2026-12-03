# Changelog

## 0.1.0

- Initial publish: document store, embedded LSP client, disk workspace facade,
  `IdeSession`, workspace seed APIs, `IdeShell` / editors, MCP tool names.
- Path containment under plugin root (open/save/create/main).
- Depends on `fluau` ^0.1.24 and `fluau_strings` ^0.1.1.
- Hosts supply `LspMessageTransport` (e.g. FRB → `fluau_ide_lsp` Analysis pump).
