# Plugin Luau IDE (host)

Experimental in-app editor for plugin sources. Generic IDE/session/runtime glue
lives in [`packages/fluau_ide`](../../packages/fluau_ide) (and related `fluau`
APIs). The example **Plugin IDE** screen only showcases: FRB transport, asset
seed paths, workspace path prefs, and host widget catalog wiring.

## Package vs demo

**Rule:** anything reusable across hosts belongs in a package. The demo supplies
host-specific inputs and composes package APIs — it must not reimplement
session / register / debug glue.

| Belongs in packages | Stays in the example (showcase) |
|---------------------|----------------------------------|
| Documents, LSP client, disk workspace, Save/create, ARB+stub refresh | `FrbLspTransport` (FRB-generated) |
| `IdeShell` / editors / debug panel chrome | Workspace path field + prefs file |
| Generic seed/copy/template APIs (**no** baked-in `assets/plugins/...`) | Passing sample asset package list into seed |
| Injected `PluginRegistrar` + default `LuaPluginBridgeRegistrar` in `fluau` | Custom Run policy only if demo-specific |
| `IdeSession`: open plugin → language → register → host/debug bind | `LuaPluginView` + `widget_serializers.g.dart` |
| `IdeHostDebugBinder` (host ↔ debug pause/resume) | Thin plugin picker UI over `listPlugins` |

Do **not** move into `fluau_ide`: FRB bindings, app widget catalog, or demo-only
persistence of the workspace path string.

```mermaid
flowchart LR
  demo[example showcase]
  ide[fluau_ide generic]
  fluau[fluau runtime]
  demo -->|"FrbLspTransport, asset paths, prefs, widgets"| ide
  demo --> fluau
  ide --> fluau
```

## Architecture

| Seam | Role |
|------|------|
| `DocumentStore` | Multi-file buffers, dirty / applyEdit |
| `LanguageService` | Completions, diagnostics, hover — **embedded** Luau LSP only |
| `WorkspaceFacade` | Open from disk, sync `_types` defs, register/run via `PluginRegistrar` |
| `IdeSession` | Open/switch plugin, recreate language, bind host+debug, register/run |
| `IdeWorkspaceSeed` | Copy caller-supplied asset packages into an empty workspace |
| `FluauIdeMcpTools` | Stable tool names for a future MCP adapter |

Language intelligence goes through an in-process LSP message pump
(`crates/fluau_ide_lsp` via FRB in the example). There is **no** child-process
`luau-lsp` spawn. The pump embeds **Luau.Analysis** (tag 0.709) through
[`fluau_analysis_sys`](../../crates/fluau_analysis_sys) — the same engine family
JohnnyMorganz `luau-lsp` uses — behind a small C ABI (diagnostics, completion,
hover). Generated `.d.luau` files are loaded as Analysis definition packages
(same inputs desktop authors already point `luau-lsp --definitions` at).

**Versioning:** each IDE/host release pins one Analysis revision (see
`fluau_analysis_sys/vendor/VERSION.txt`). Keep `fluau`, `fluau_ide`, and
`fluau_ide_lsp` on the same release train so language semantics stay aligned
with the runtime. Analysis is a private Luau copy (localized symbols) so it
can coexist with mlua’s Luau in one binary.

Editor chrome uses [`re_editor`](https://pub.dev/packages/re_editor) with Lua
highlighting. Debugging is a **first-class IdeShell concern**: attach /
breakpoints live in the editor gutter, the current PC uses selection
highlighting, a pause strip shows stack/locals, and **Run rebinds** attach +
breakpoints after the host recreates the Lua session (`stopPlugin` always
detaches on the Rust side). Wire `FluauDebugController` through
`IdeHostDebugBinder` (or `IdeSession`) so finished continue/step responses
reach the preview host.

See also [DEBUGGER.md](DEBUGGER.md) and the monorepo
[security assessments](../security/README.md) program (Analysis C ABI, IDE
paths, plugin text).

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
