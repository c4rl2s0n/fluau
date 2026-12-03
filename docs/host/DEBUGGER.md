# Plugin debugger (host)

Optional Luau debugging for a running plugin session: breakpoints, step-into,
stack/locals (including closure upvalues), and a source pane. The **Dart
package ships only the controller**; Material (or other) debugger UI stays in
the host — see the example’s debugger screens.

## Enable

1. Depend on crates.io `fluau` with Cargo feature **`debug-runtime`** (in
   addition to the default `runtime`).
2. Expose debug FRB APIs (bootstrap stamps the façade; regenerate FRB after
   upgrading). Required surface includes attach/detach, breakpoints, stack,
   locals, continue/step, sources, plus:
   - an async **render-await-debug** entry (or equivalent) that parks until
     continue finishes, and
   - a **`debugPauseEvents`** stream for out-of-band pauses.
3. Bind a `LuaPluginBridge` that forwards those methods (stamped
   `fluau_bridge.g.dart`).
4. Use `package:fluau/debug.dart` → `FluauDebugController` for one plugin id.

Without `debug-runtime`, production entrypoints stay on the normal sync call
path; attach APIs are unavailable.

## Host contract

Pauses are delivered two ways (same JSON payload):

| Path | When |
|------|------|
| In-band `PluginResponse.debugPauseJson` | A Dart-started round (event/render) parks before finishing |
| Out-of-band `debugPauseEvents` stream | Especially when **Rust** started the round (async await-debug) |

Continue / step return:

- still paused → `{ "status": "paused", "pause": … }`
- finished → `{ "status": "finished", "response": { widgetJson, provideResults } }`

Always apply a finished round with `PluginHostController.applyResponse` (or
your equivalent). Do **not** special-case “bootstrap again” on unpause; the
finished response is a normal plugin round result.

```mermaid
flowchart LR
  Entry[Event or async render] --> Park[invoke parks]
  Park --> Stream[debugPauseEvents]
  Park --> InBand[debugPauseJson]
  Stream --> UI[Debugger UI]
  InBand --> UI
  UI --> Cont[continue or step]
  Cont -->|finished| Apply[applyResponse]
```

## Controller usage

Typical host wiring:

1. `FluauDebugController(pluginId: …)` — subscribes to the pause stream when the
   bridge provides it.
2. `attach()` after the session is started; `loadSources()` for the file list.
3. Set breakpoints by chunk name (`@pluginId` for main, `@module` for modules)
   and 1-based lines (Luau may snap to the next executable line).
4. On pause (stream or `debugPauseJson`), `applyPauseJson` drives stack/locals
   and the source PC highlight.
5. `continueExecution` / `stepInto` / `stepOver` / `stepOut`; when status is
   finished, take `finishedResponse` and `applyResponse` on the plugin host.
6. Optional: `runRenderAwaitDebug()` for a Rust-first render that waits through
   pauses and returns the final `PluginResponseDto`.

Compile plugin scripts with debug info (optimization off / debug level on) so
line breakpoints and locals resolve reliably.

## What you can inspect

- **Current line** — pause frames include chunk `source` + `line`; the example
  source pane highlights the PC and scrolls to it.
- **Locals and upvalues** — frame bindings include a `kind` of `local` or
  `upvalue`. Closure state such as a counter’s `count` appears as an upvalue
  when paused inside the handler.
- **Step-into / over / out** — into advances to the next source line at any
  depth; over stays at the current stack depth (skips callees); out returns to
  the caller. Instruction-level hooks on the same line are collapsed. Singlestep
  is applied on the paused coroutine thread, not only the host main state.

## Example

The repo example opens a **Plugin debugger** screen: preview + source/stack/locals
UI, plus **Run render (Rust)** for the async entry. The **Plugin IDE** also
embeds debug (gutter, PC highlight, pause stack/locals, rebind-on-Run) — see
[IDE.md](IDE.md). Copy either shell; keep using `FluauDebugController` either way.

## Limits

- Opt-in attach per plugin; not a full IDE (no watches, value edit, or deep
  table expansion yet).
- Tables/functions serialize as type stubs in the locals pane.
- Live re-query after pause still reads the snapshot taken at the break.
