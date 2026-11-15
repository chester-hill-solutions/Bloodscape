# Rust application

`crab-app` is the primary application target and builds the `crabscape` executable.
It composes Rune/Harbour, `crab-state`, `crab-cef`, `crab-agent` and `crab-protocol`
under one workspace document and one file-store writer. The accepted consumer
was moved here from the Rune spike; the spike compatibility target uses the
same application source. [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole execution plan.

## Build and package

Use macOS arm64, Xcode command-line tools, Python 3.10 or newer, and Rust 1.99.1
with rustfmt. Rune and its matching `wgpu-hal` fork are locked to Git revision
`cfd4340f700f4534bfd56af4923cde925a512682`. Cargo resolves them directly; an
ignored Rune checkout or evaluation workspace is unnecessary.

From the repository root:

```sh
rustup toolchain install 1.99.1 --component rustfmt
python3 scripts/build-rust-app.py --profile dev
python3 scripts/package-rust-app.py \
  --build-receipt .cache/crab-rust/build.json \
  --output dist/CrabScape.app
```

The build command prepares pinned CEF 150.0.9 / Chromium 150.0.7871.46 with API
14800, builds the Rust app and helper, and records source/binary inputs. CEF
is loaded dynamically and requires no Swift build or host. The packager checks
source/binary hashes and linkage, embeds the framework and helper aliases,
and ad-hoc signs the bundle. This is a development package; distribution
signing, notarization, installation/update and real-profile acceptance remain open.

CEF acquisition can also run independently:

```sh
python3 scripts/prepare-rust-cef.py
python3 scripts/prepare-rust-cef.py --archive /path/to/pinned-sdk.tar.bz2
python3 scripts/prepare-rust-cef.py --sdk /path/to/unsigned-pinned-sdk
```

The default cache is `.cache/crab-rust/cef`. Downloaded archives are SHA-256 checked before extraction. Existing SDK
verification checks the framework executable SHA-256, version and API hash. A failed download/extraction
does not become a reusable SDK. `--cef-sdk` on the build command verifies an
existing unsigned SDK; a previously signed app framework is not the raw SDK.

## Launch configuration

`crabscape --help` and `--version` return before CEF loads. Outside a bundle,
provide `--cef-framework` and `--cef-helper`. Normal launch uses the system
keychain and `~/Library/Application Support/CrabScape Rust`, separate from legacy
profiles. `--support-dir` selects another location; this is not a legacy-store importer.

For a disposable mixed-profile candidate:

```sh
python3 scripts/package-rust-app.py \
  --build-receipt .cache/crab-rust/build.json \
  --output dist/CrabScape-Disposable.app \
  --disposable --private-profiles --agent-journey
```

`--disposable` explicitly selects Chromium’s mock keychain and a separate
`CrabScape Rust Disposable` default support directory. Profile flags enable
persistent A/B spaces, an optional in-memory Private space, and an optional
dedicated nonprivate Agent space. Agent mode is opt-in. Its immutable session
grant binds the exact Agent profile; personal/private page content is outside
that grant. App-owned topology metadata remains visible according to the
existing agent contract. Ordinary agent tabs are omitted from saved workspaces
unless explicitly retained; disconnect cancels pending work and leaves tabs live.
Agent cookies are not described as private-session storage.

The provider advertises all 69 descriptors and executes eleven tools:
`capabilities`, six browser-state reads, `open_tab`, `navigate`,
`wait_for_navigation` and `get_page_text`. Remaining tools, Send and Snip do
not claim execution. Private identity/tabs/drafts are recreated on restart.
Use the same profile/agent launch flags when restoring that candidate’s support
directory; unsupported topology is refused with the file preserved.

## Checks

```sh
cargo +1.99.1 fmt --manifest-path rust/Cargo.toml --all -- --check
cargo +1.99.1 check --manifest-path rust/Cargo.toml --workspace --all-features --all-targets --locked
cargo +1.99.1 test --manifest-path rust/Cargo.toml --workspace --all-features --locked
python3 -m unittest discover -s scripts -p test_prepare_rust_cef.py
```

After fetching dependencies, Cargo checks also support `--offline`. Rust CI
includes the product target. A configured workflow is not an observed remote pass.
Sanitized compatibility fixtures retain their source-derived provenance beside
them; live Swift execution is not required for Rust checks.

## Recorded acceptance

[V26 product acceptance](../spike/rune-cef/rust-product-validation.json) records
180 distinct Rust tests (142 core + 38 app), 13 SDK/packaging checks, a clean
source-export build/package with identical binary hashes, and the actual CEF
mixed-profile agent journey. Personal typing kept focus during background agent
work; disconnect left agent tabs live. Restart kept A/B markers, recreated
Private with a fresh identity and empty storage/draft, and omitted unretained
agent tabs. Two audited exits left zero owned processes, an unlocked writer and
no endpoint. V26 is left open in a third review session; the temporary clean
proof bundle and superseded V25 preview were removed. The clean build was dev;
remote CI and release/distribution acceptance are not claimed.

Historical receipts describe bounded capture-time acceptance, not the current
process inventory or a distribution pass. The V25 [authentication/private
receipt](../spike/rune-cef/rust-auth-private-validation.json) records 170 Rust
tests and 45 fixture tests, nine fixed-loopback Basic-auth challenges, private
context retirement/restart and two clean exits. Earlier accepted slices cover
[browsing](../spike/rune-cef/rust-native-browser-validation.json),
[store/dialog lifecycle](../spike/rune-cef/rust-native-flows-validation.json),
[agent reads](../spike/rune-cef/rust-agent-read-validation.json),
[owned tabs/Find](../spike/rune-cef/rust-agent-journey-validation.json),
[permissions/downloads](../spike/rune-cef/rust-native-services-validation.json),
[keyboard](../spike/rune-cef/rust-keyboard-validation.json) and
[persistent profiles](../spike/rune-cef/rust-profile-validation.json).

Real providers, keychain behavior, real-store migration, full accessibility,
remaining native/tool families and complete Swift retirement remain open.
The 75-case browser ledger and the exact AUTH-05 exception remain unchanged.
