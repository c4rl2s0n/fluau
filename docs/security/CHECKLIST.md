# Security checklist

Tick items during a campaign. Tags: `analysis` `ide` `fluau` `codegen` `strings` `host-example`.

## A. Filepaths / FS / workspace

- [ ] **A1** `ide` — `createFile` rejects `..`, absolute, empty
- [ ] **A2** `ide` — `ensureOpen('../…')` cannot read outside plugin root
- [ ] **A3** `ide` — `saveAll` / `_writeFile` with dirty `../` path cannot write outside
- [ ] **A4** `ide` — `plugin.yaml` `main: ../outside.lua` refused or contained on open/register
- [ ] **A5** `ide` — module paths with `..` contained
- [ ] **A6** `ide` — symlink at join target: write does not escape (or documented reject)
- [ ] **A7** `ide` — seed AssetManifest relative keys with `..` contained
- [ ] **A8** `fluau` — `assets/`-prefixed module/main does not load arbitrary host assets beyond policy
- [ ] **A9** `host-example` — workspace path prefs treated as high-trust (documented)
- [ ] **A10** `codegen` — output paths stay under configured package root

## B. User-controlled text

- [ ] **B1** `ide`/`fluau` — hostile / non-map YAML fails closed
- [ ] **B2** `ide` — `displayName` cannot break YAML/ARB in templates
- [ ] **B3** `strings`/`fluau` — ARB keys sanitized or rejected in stubs
- [ ] **B4** `fluau` — ARB over `kFluauArbMaxChars` errors
- [ ] **B5** `fluau` — malformed debug pause / continue JSON no crash; wrong pluginId ignored
- [ ] **B6** `fluau` — huge / malformed widgetJson handled
- [ ] **B7** `ide` — MCP `applyEdit`→`registerRun` documented as full trust; authz host duty

## C. Analysis C ABI / LSP

- [ ] **C1** `analysis` — doc/def > 2 MiB rejected without abort
- [ ] **C2** `analysis` — hostile URIs (`../`, `file://`, overlong) no FS open
- [ ] **C3** `analysis` — deep/nested / adversarial `.d.luau` bounded failure
- [ ] **C4** `analysis` — extreme line/character completion/hover no abort
- [ ] **C5** `analysis` — malformed LSP JSON / missing params → Err, no crash
- [ ] **C6** `analysis` — large LSP message budget (or documented gap)
- [ ] **C7** `analysis` — session/def storm memory behavior noted

## D. Grants / sandbox / register

- [ ] **D1** `fluau` — grant for unrequested API rejected
- [ ] **D2** `fluau` — unknown host API id rejected when APIs registered
- [ ] **D3** `fluau`/`ide` — `grants == null` auto-grants all requested (**document or change**)
- [ ] **D4** `fluau` — fingerprint missing / non-canonical JSON behavior documented/tested
- [ ] **D5** `fluau` — re-register same id replaces script; strings retention documented/tested
- [ ] **D6** `fluau` — ungated host call from Lua denied by PermissionGate
- [ ] **D7** `fluau` — locale resolve / plugin id collision notes

## E. Codegen / strings

- [ ] **E1** `codegen` — malicious `luaName` / enum / prop cannot break generated Rust/Luau/Dart
- [ ] **E2** `strings` — malicious ARB id cannot break stub
- [ ] **E3** `codegen` — bootstrap path writes stay intended

## F. Host example (backlog-friendly)

- [ ] **F1** `host-example` — HTTP redirect off allowlist
- [ ] **F2** `host-example` — suffix allowlist over-match (`com`)
- [ ] **F3** `host-example` — header / cookie jar cross-host notes
- [ ] **F4** `host-example` — crypto cost / large body DoS notes
- [ ] **F5** `host-example` — sync FRB UI-hang risk noted
- [ ] **F6** `host-example` — log leakage of plugin text noted
