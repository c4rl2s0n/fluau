# Prompt: Runtime grants / sandbox / register

1. Read checklist section **D**.
2. Audit `crates/fluau` session/registry/permissions and Dart grant store / PluginHostController.
3. Document `grants == null` behavior; fingerprint edge cases; re-register races.
4. Run existing permission/grant tests; note gaps.
5. Return severity-tagged findings.
