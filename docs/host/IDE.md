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
highlighting. Debugging is a **first-class IdeShell concern**: attach /
breakpoints live in the editor gutter, the current PC uses selection
highlighting, a pause strip shows stack/locals, and **Run rebinds** attach +
breakpoints after the host recreates the Lua session (`stopPlugin` always
detaches on the Rust side). Wire `FluauDebugController` and apply finished
continue/step responses to the preview host (see the example Plugin IDE).

See also [DEBUGGER.md](DEBUGGER.md).

## Flutter layout for IDE chrome

Prefer ordinary flex layout for host IDE UI:

- Structure with `Column` / `Row` / `Expanded` / `Flexible` and theme
  `Padding` / spacing — not structural `Stack` / `Positioned`.
- Keep toolbars as fixed-height rows with compact density rather than
  overlapping actions.
- Editor **indicators** (line numbers, breakpoint gutter) may **paint** at
  scroll metrics the way `re_editor` does; that is indicator drawing, not
  chrome layout.

Agents that spawn `flutter run` for DTD/UI checks should **quit the session**
when finished so the desktop window does not linger.
