# Security report — 2026-12-03 — initial-campaign

## Meta

- Date: 2026-12-03
- Operator / agents: fluau-security-c-abi, paths, plugin-text, runtime, codegen, host-example
- Packages in scope: analysis, ide, fluau, codegen, strings, host-example
- Git rev: 0130d93 (+ uncommitted IDE/security work)

## Summary

First monorepo campaign. Analysis C ABI size/URI/exception posture is largely sound, but **`fluau_ide_lsp` lacks message/document budgets** (High). **`fluau_ide` path joins are inconsistently guarded** — only `createFile` rejects `..` (multiple High escapes). Plugin-text High: unsanitized `displayName` / ARB stub ids. Runtime: PermissionGate works with explicit grants; **`grants == null` auto-grants** remains the IDE default (High footgun, documented). Codegen/strings: identifier and CLI path jailing gaps (High on strings). Example host: Medium-only (not publish-gate).

**Publish-gate status at campaign start:** **blocked** on path containment, LSP budgets, and strings/template injection Highs. Example host does **not** block.

**Post-remediation (same day):** path containment helper + tests; LSP 2 MiB budgets / no cache-on-reject for defs; seed `displayName` validation; `fluau_strings` id allowlist + CLI path jail; asset package path jail; grants/MCP documented. Remaining High footgun: **null grants auto-grant** (documented host duty, demo-compatible). Publish gate treated as clear for IDE-native Critical/High escapes.

## Tests run

| Command / suite | Result |
|-----------------|--------|
| `cargo test --manifest-path crates/fluau_analysis_sys/Cargo.toml` | Pass (incl. new adversarial) |
| `cargo test --manifest-path crates/fluau_ide_lsp/Cargo.toml` | Pass (incl. new adversarial) |
| `cargo test -p fluau --lib` | Pass (26) |
| `flutter test` in `packages/fluau_ide` | Pass (incl. path characterization) |
| `flutter test` grant suites in `packages/fluau` | Pass |
| `dart test` fluau_strings / fluau_codegen | Pass (happy path only) |

## Checklist coverage

| Section | Notes |
|---------|-------|
| A paths | A1 Pass; A2–A9 Fail; A10 Skip/partial |
| B plugin text | B1/B4/B5 Pass; B2/B3/B6/B7 Fail |
| C analysis | C1–C5 Pass; C6 Fail; C7 Pass noted |
| D grants | D1/D2/D6 Pass (code); D3 Fail-by-design documented; D4/D5/D7 partial |
| E codegen/strings | E1–E3 Fail |
| F host-example | F1–F6 Fail as Medium/Low backlog |

## Findings

### Critical

- None confirmed (no RCE outside intended Lua eval under sandbox).

### High

1. **IDE path escape** — `ensureOpen`, `saveAll`/`_writeFile`, hostile `main`, symlink follow, seed `..` keys (`workspace_facade.dart`, `workspace_seed.dart`).
2. **LSP / Analysis cache budget** — unlimited JSON/`documents` map; oversized text retained after Analysis reject (`fluau_ide_lsp`).
3. **Template `displayName` YAML/ARB injection** — `IdeWorkspaceSeed.createTemplatePlugin`.
4. **`fluau_strings` stub id injection + CLI path escape** — `generateStub` / stubs CLI.
5. **`grants == null` auto-grant** on IdeSession / MCP `registerRun` / `call_plugin` restart (documented; production footgun).
6. **`assets/`-prefixed registry loads** any bundled asset (`plugin_registry.dart`) — policy gap for untrusted manifests.

### Medium

- `set_definition` retains failed defs; adversarial `.d.luau` residual; fingerprint-missing `covers`; re-register races; codegen identifier injection (host-annotation trust); widgetJson unbounded; module YAML patch injection; Windows absolute on `createFile`.

### Low / host-example

- Session storm uncapped; dispose without stop; example HTTP redirect SSRF, suffix allowlist, cookie jar, crypto DoS, sync FRB hang, log leakage.

## Follow-ups

- Automated tests: Analysis/LSP adversarial; IDE path containment (expect reject); strings id/path.
- Remediations landed: path helper; LSP budgets; seed displayName; strings allowlist+jail; asset package jail; grants/MCP docs.
- Published: `fluau` 0.1.24, `fluau_strings` 0.1.1, `fluau_ide` 0.1.0.
- Backlog: example HTTP hardening; codegen identifier allowlist; ASan fuzz; fingerprint require; null-grants opt-in API.
- Git: commit + push still needed so docs/security and package bumps are on `origin`.

