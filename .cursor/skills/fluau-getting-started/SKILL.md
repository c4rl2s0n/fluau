---
name: fluau-getting-started
description: >-
  Run the fluau example or create a first Luau plugin. Use when onboarding to
  fluau, asking how to get started, or needing the FRB prerequisite.
---

# fluau getting started

1. Read [docs/GETTING_STARTED.md](../../../docs/GETTING_STARTED.md).
2. For a runnable host, use the [example/](../../../example/) app (`counter`).
3. Do not invent FRB-from-zero steps — link to flutter_rust_bridge docs as in Getting Started.

## Agent: flutter run / DTD sessions

When you spawn `flutter run` (especially with `--print-dtd`) for UI or DTD
verification, **quit the session before ending the turn** so the desktop window
does not linger for the user. Prefer sending `q` to the `flutter run` process
stdin; otherwise terminate that PID cleanly.
