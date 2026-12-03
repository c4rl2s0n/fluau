# Plugin Luau IDE (host)

Experimental in-app editor for plugin sources. Lives in path package
[`packages/fluau_ide`](../../packages/fluau_ide) and the example **Plugin IDE**
screen.

## Architecture

| Seam | Role |
|------|------|
| `DocumentStore` | Multi-file buffers, dirty / applyEdit |
| `LanguageService` | Completions, diagnostics, hover — **embedded** Luau LSP only |
| `WorkspaceFacade` | Open from assets, sync `_types` defs, register/run |
| `FluauIdeMcpTools` | Stable tool names for a future MCP adapter |

Language intelligence goes through an in-process LSP message pump
(`crates/fluau_ide_lsp` via FRB in the example). There is **no** child-process
`luau-lsp` spawn. Generated `.d.luau` files are definition inputs for that
embed (same files desktop authors already use), not a hand-rolled symbol scrape.

Editor chrome uses [`re_editor`](https://pub.dev/packages/re_editor) with Lua
highlighting; wire `FluauDebugController` for breakpoints / step.

See also [DEBUGGER.md](DEBUGGER.md).
