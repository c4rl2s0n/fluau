# fluau_analysis_sys

Private **Luau.Analysis** (tag **0.709**) embed for [`fluau_ide_lsp`](../fluau_ide_lsp).

## What this is

- Vendored `Analysis/` from [luau-lang/luau](https://github.com/luau-lang/luau) `0.709`
- Object code for Ast/Common/Config/Compiler/VM from `luau0-src 0.18.3+luau709`
- Thin C ABI (`shim/fluau_analysis.h`) + Rust wrapper (`AnalysisSession`)
- Symbols localized to `fluau_analysis_*` so this stack can link **beside** mlua’s older Luau without collisions

## Security

- Length-prefixed UTF-8; max 2 MiB per source/def
- No filesystem open APIs; in-memory modules only
- C++ exceptions caught at the ABI boundary
- `TypeCheckLimits` / module time limit (~2s) on checks

## Version pin

See [`vendor/VERSION.txt`](vendor/VERSION.txt). Bump Analysis and `luau0-src` together; keep `fluau_ide_lsp` on the same release train as host `fluau`.
