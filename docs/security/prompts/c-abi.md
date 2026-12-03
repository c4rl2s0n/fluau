# Prompt: Analysis C ABI + LSP

Repo root: fluau monorepo.

1. Read `docs/security/THREAT_MODEL.md` and checklist section **C**.
2. Review `crates/fluau_analysis_sys` (shim + Rust wrapper) and `crates/fluau_ide_lsp`.
3. Run `cargo test -p fluau_analysis_sys -p fluau_ide_lsp`.
4. Attempt or propose adversarial cases: oversized inputs, hostile URIs, bad LSP JSON, extreme positions, definition storms.
5. Return: tests run, pass/fail, findings with severity (Critical/High/Medium/Low), file:line refs, suggested automated tests.
