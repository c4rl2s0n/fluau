# Prompt: Filepaths / FS / workspace

1. Read `docs/security/CHECKLIST.md` section **A**.
2. Audit `packages/fluau_ide` (`workspace_facade.dart`, `workspace_seed.dart`) and `packages/fluau` plugin registry path joins.
3. Confirm which APIs reject `..` / absolute paths and which do not.
4. Note symlink and `assets/`-prefix behaviors.
5. Return findings with severity + concrete Dart test cases.
