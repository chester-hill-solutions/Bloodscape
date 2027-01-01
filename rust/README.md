# CrabScape Rust workspace

For the current desktop browser and its `crab` executable, see the
[Blood build](../blood/README.md#build-and-run). The Cargo workspace contains:

- [`crab-headless`](crab-headless/README.md), the Linux Chromium service, and
  [`crab-mcp`](crab-mcp/README.md), its stdio proxy. The
  [Rust workflow](../.github/workflows/rust.yml) builds both on Ubuntu and
  exercises the container with and without a virtual display.
- `crab-app`, the earlier macOS desktop application. It builds `crabscape`
  using Rune/Harbour, `crab-state`, `crab-cef`, `crab-agent` and `crab-protocol`.
  The desktop instructions below apply to this executable.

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
`CrabScape Rust Disposable` default support directory. Profiles are the product
topology: first run mints one durable "Personal" profile, and the always-visible
`Profile · <name>` control opens a switcher that creates, renames and switches
person profiles, renames the current one, deletes a stored profile behind a
confirming press and opens one session-only private space. Each profile has its
own CEF request context; private profiles are in-memory and projected out of the
saved workspace. Settled pages are recorded in `history.json` with the tab's
own profile, the omnibox suggests only the current profile's visits, and `⌘D`
saves or removes the active page in `bookmarks.json`, and the Library panel
lists, searches, opens and removes history, bookmarks and finished downloads per
profile. `--profiles` is accepted as a no-op for existing packaging
scripts; `--private-profiles` still opens a private space at launch. Agent mode
is opt-in and its immutable session grant binds the exact dedicated Agent
profile; personal/private page content is outside that grant. App-owned topology
metadata remains visible according to the existing agent contract. Ordinary
agent tabs are omitted from saved workspaces unless explicitly retained;
disconnect cancels pending work and leaves tabs live. Agent cookies are not
described as private-session storage.

The provider advertises all 69 descriptors and executes twenty of them: the
browser-state reads, tab creation and navigation, page text and the page actions.
`capabilities` reports the set a connection actually implements, and
[AGENT-SURFACE.md](../AGENT-SURFACE.md) is the contract. Declared-but-unimplemented
tools, Send and Snip do not claim execution. Private identity/tabs/drafts are
recreated on restart.
Use the same profile/agent launch flags when restoring that candidate’s support
directory; unsupported topology is refused with the file preserved.

Tab rows carry their own controls: in-place rename from a double-click, the
right-click menu or the row's `⋯`, pin on hover, close on every row, and
drag-reorder. The pane's `⋯` panel holds the split actions, and the tab column's
footer is `New tab` only — folders are still modelled in `crab-state` but the
chrome no longer creates them.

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

Preview bundles are development output, rebuilt with the packager above; the
review previews named in earlier revisions (V29, Library P20) are not kept in the
tree. Their receipts are in [`evidence/`](../evidence/README.md).

[Profile-slice acceptance](../evidence/profile-slice-validation.json) records
the person-profile surface: durable first-run identity, create, switch, rename,
one session-only private space, the restart projection and a confirmed delete
with the startup cache purge, the native Profile menu, per-profile history, bookmarks and downloads, the
Library panel and the toolbar star, with 271 Rust tests
and the packaged native journeys (the generator is in git history at `897c114e`). `.plan/profile-parity.md` is the design and
parity record.

[V29 Harbour acceptance](../evidence/rust-harbour-validation.json) records
201 distinct Rust tests (146 core + 55 app), 13 SDK/packaging checks and the
packaged native rename/pin/reorder, live-title, blank-tab and current-space
address-picker journeys. Page inputs and chat drafts kept focus and values;
explicit native review took focus correctly. The mixed-profile agent verifier
passed 62 request summaries with 59 digest-only audit entries. Names, pins and
order survived restart; Private and unretained Agent tabs were omitted from
the saved workspace. Two audited exits left zero owned processes, an unlocked
writer and no endpoint. V29 is open in a third review session. Superseded
V26/V27/V28 generated previews were removed, with profiles and evidence retained.

The earlier [V26 product acceptance](../evidence/rust-product-validation.json)
records the R1/R2 promotion and a clean source-export build/package with identical
browser/helper hashes. That clean-export result applies to V26. Use a separate
Cargo target directory for source-export checks: test binaries may embed their
checkout path for fixture reads. V29 has a complete 86-input compile-source archive.
Remote CI, release/distribution, compact-layout, IME and VoiceOver acceptance
remain open.

Historical receipts describe bounded capture-time acceptance, not the current
process inventory or a distribution pass. The V25 [authentication/private
receipt](../evidence/rust-auth-private-validation.json) records 170 Rust
tests and 45 fixture tests, nine fixed-loopback Basic-auth challenges, private
context retirement/restart and two clean exits. Earlier accepted slices cover
[browsing](../evidence/rust-native-browser-validation.json),
[store/dialog lifecycle](../evidence/rust-native-flows-validation.json),
[agent reads](../evidence/rust-agent-read-validation.json),
[owned tabs/Find](../evidence/rust-agent-journey-validation.json),
[permissions/downloads](../evidence/rust-native-services-validation.json),
[keyboard](../evidence/rust-keyboard-validation.json) and
[persistent profiles](../evidence/rust-profile-validation.json).

Real providers, keychain behavior, real-store migration, full accessibility and
the remaining native/tool families remain open.
The 75-case browser ledger and the exact AUTH-05 exception remain unchanged.
What is left to build is [MASTER-PLAN.md](../MASTER-PLAN.md) §3: the next slice is
a second window (W2), now that the shell's window state is its own `WindowUI`
rather than fields shared with the app half.
