# fluau (Rust)

Sandboxed Luau plugin runtime for Flutter hosts. Pair with the
[`fluau`](https://pub.dev/packages/fluau) Dart package and a Flutter–Rust bridge
(e.g. [flutter_rust_bridge](https://cjycode.com/flutter_rust_bridge/)).

## Features

| Feature | Purpose |
|---------|---------|
| `runtime` (default) | Session, sandbox, PermissionGate, HostApi registry, re-exported macros |
| `debug-runtime` | Optional Luau breakpoints, step-into, stack/locals, pause stream |
| `stub-gen` | Emit `host.d.luau` stubs from annotated HostAPI sources in `build.rs` |

With `runtime`, this crate also re-exports **`mlua`** and **`serde_json`**
(`fluau::mlua`, `fluau::serde_json`) so generated `lua_engine`, HostAPIs, and
`#[host_module]` expansions do not need a direct `mlua` Cargo entry. Prefer
**0.1.2+** for that surface. Register HostAPIs with `HostApiEntry::new(...).intent(...)`
(intents/checkers/session hooks live on the entry; see docs).

## Usage

```toml
[dependencies]
fluau = "0.1"

[build-dependencies]
fluau = { version = "0.1", default-features = false, features = ["stub-gen"] }
```

```rust
// build.rs — stamped by `dart run fluau:bootstrap`
fn main() {
    fluau::emit_host_stubs();
}
```

```rust
use fluau::{setup, SetupOptions, host_module};
```

`emit_host_stubs` (behind `stub-gen`) scans the crate `src/` tree and writes
`host.d.luau` using `fluau.yaml` (`stubs.host_d_luau`, optional `rust.host_apis`).
Bootstrap stamps the build-dep line and `build.rs` so you do not hand-wire them.

Proc-macros also live in [`fluau_macros`](https://crates.io/crates/fluau_macros);
prefer the re-exports from this crate.
