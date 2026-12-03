---
name: fluau-security-assess
description: >-
  Run or extend fluau monorepo security assessments (Analysis C ABI, IDE paths,
  plugin text, grants, codegen). Use when the user asks for a security test,
  security campaign, adversarial review, or fluau_ide publish readiness.
---

# fluau security assess

1. Read [docs/security/README.md](../../../docs/security/README.md).
2. Follow the threat model and checklist linked from that README.
3. Prefer launching theme prompts under `docs/security/prompts/` (or the
   matching `.cursor/agents/fluau-security-*.md` agents).
4. Write outcomes with [docs/security/reports/TEMPLATE.md](../../../docs/security/reports/TEMPLATE.md).
5. Do not invent a parallel checklist — extend `docs/security/CHECKLIST.md`.
