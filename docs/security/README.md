# Security assessments (fluau monorepo)

Repeatable security testing for all published Dart packages and related native
crates. Reports stay in-repo so later runs can **repeat and extend** coverage.

## Packages in scope

| Tag | Surface |
|-----|---------|
| `analysis` | `crates/fluau_analysis_sys`, `crates/fluau_ide_lsp`, FRB `ide_lsp_*` |
| `ide` | `packages/fluau_ide` |
| `fluau` | `packages/fluau`, `crates/fluau` |
| `codegen` | `packages/fluau_codegen` |
| `strings` | `packages/fluau_strings` |
| `host-example` | `example/` FRB + demo host APIs (checklist; not published) |

C / Analysis work is **especially relevant to the IDE language stack**; path,
plugin-text, grants, and codegen vectors apply across packages.

## How to re-run

1. Read [THREAT_MODEL.md](THREAT_MODEL.md) and tick [CHECKLIST.md](CHECKLIST.md).
2. Launch agents with prompts under [prompts/](prompts/) (or invoke project
   skills / agents that point here — see `.cursor/skills/fluau-security-*` and
   `.cursor/agents/`).
3. Run automated filters:

```bash
# crates are standalone manifests (no root Cargo workspace):
cargo test --manifest-path crates/fluau_analysis_sys/Cargo.toml
cargo test --manifest-path crates/fluau_ide_lsp/Cargo.toml
cargo test --manifest-path crates/fluau/Cargo.toml --lib

cd packages/fluau_ide && flutter test
cd packages/fluau && flutter test
cd packages/fluau_strings && dart test
cd packages/fluau_codegen && dart test
```

4. Copy [reports/TEMPLATE.md](reports/TEMPLATE.md) to
   `reports/YYYY-MM-DD-<slug>.md`, fill outcomes, link new tests.

## Severity / publish gate

| Severity | Meaning |
|----------|---------|
| Critical | Exploit or crash on untrusted plugin/workspace input; must fix before publish |
| High | Likely path escape, grant bypass, or reliable DoS on native stack |
| Medium | Defense-in-depth / host-example-only / requires uncommon setup |
| Low | Hardening, docs, or theoretical |

**`fluau_ide` publish gate:** no open Critical/High on published packages or the
IDE Analysis/LSP stack. Example-host-only findings may remain Medium backlog.

## Related docs

- [docs/host/IDE.md](../host/IDE.md) — package vs demo IDE split
- [docs/concepts/ARCHITECTURE.md](../concepts/ARCHITECTURE.md) — runtime PermissionGate
- [crates/fluau_analysis_sys/README.md](../../crates/fluau_analysis_sys/README.md) — Analysis ABI safety notes
