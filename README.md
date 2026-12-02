# crab-browser

**The application is called CrabScape.** The repository remains `crab-browser`.

A macOS browser built so that **agents can drive it safely** — not a browser with an
automation bolt-on, but one where the agent surface and the safety boundary were designed
into the structure before the first feature.

Status: the product is the Rust application in [`rust/`](rust/README.md) — Rune/Harbour UI
over CEF/Chromium, one workspace document and one writer, with the agent surface as part of
the browser rather than a driver beside it. The Swift application that proved the engine and
the boundary came first and is **retired**: it is no longer in the tree (it remains in git
history at `897c114e`), and nothing in the build, test, package or release path depends on
Swift. [`MASTER-PLAN.md`](MASTER-PLAN.md) owns sequencing and acceptance;
[`ARCHITECTURE.md`](ARCHITECTURE.md) records why the pieces are shaped this way.

## What it does

- **Browsing.** Tabs in a sidebar, spaces per profile, panes that split right or down and
  rearrange by drag, the address bar with validation, Find, downloads, history and
  bookmarks per profile.
- **Profiles.** First run mints one durable "Personal" profile. `Profile · <name>` creates,
  switches, renames and deletes person profiles and opens one session-only private space.
  Each profile has its own CEF request context; private profiles are never written to disk.
- **Agent surface.** A bound set of tools over the browser's own model — windows, spaces,
  tabs, pages — with immutable per-session grants bound to a dedicated Agent profile,
  approval parking for sensitive origins, digest-only audit, and pause/resume/end.
  [`AGENT-SURFACE.md`](AGENT-SURFACE.md) is the contract: 69 descriptors, with the
  browser-state reads and tab actions executing today.
- **Headless.** [`rust/crab-headless`](rust/crab-headless/README.md) runs the same protocol
  against headless Chromium for Linux, as an org container
  (`ghcr.io/chester-hill-solutions/crab-headless:v0.1.0`, pin the digest;
  [`VM.md`](rust/crab-headless/VM.md)). Opt-in `--headed` runs a real window on
  Xvfb, with per-conversation locale, timezone, user agent and egress proxy.

## Build, run, test

Use macOS arm64, Xcode command-line tools, Python 3.10+, and Rust 1.99.1 with rustfmt.
Rune and its matching `wgpu-hal` fork are pinned to a Git revision; CEF is acquired
separately and checked by hash. Nothing else is required.

```sh
rustup toolchain install 1.99.1 --component rustfmt

cargo +1.99.1 test --manifest-path rust/Cargo.toml --workspace --all-features --locked
cargo +1.99.1 fmt --manifest-path rust/Cargo.toml --all -- --check

python3 scripts/build-rust-app.py --profile dev --receipt .cache/crab-rust/build.json
python3 scripts/package-rust-app.py \
  --build-receipt .cache/crab-rust/build.json \
  --output dist/CrabScape.app
open dist/CrabScape.app
```

`build-rust-app.py` fetches and verifies the pinned CEF SDK, builds `crabscape` and the CEF
helper, and records source and binary hashes; `package-rust-app.py` re-checks them, embeds
the framework and helper aliases, and ad-hoc signs the bundle. This is a development
package: distribution signing, notarization, installation/update and real-profile acceptance
remain open.

Disposable runs never touch the personal support directory or the keychain:

```sh
python3 scripts/package-rust-app.py \
  --build-receipt .cache/crab-rust/build.json \
  --output dist/CrabScape-Disposable.app --disposable
```

CI runs the same checks plus the package boundary tests in
[`rust.yml`](.github/workflows/rust.yml) and the headless build in the same workflow.

## Driving it without focus

The shell can be driven, inspected and rearranged while it stays in the background: launch
with `--agent-ui` and it opens a person-level socket under the support directory (mode
`0600`, no TCP). `scripts/shell-control.py --support <dir> state|navigate|new_tab|select_tab|
split|rotate_panes|move_tab|equalize_panes|…` is the reference client. It is a person's
channel — page content and approval/grant operations are deliberately outside it.

## Where things live

| Area | Path |
|---|---|
| Application, Rune UI, shell view | [`rust/crab-app`](rust/crab-app) |
| Workspace model, transitions, stores | [`rust/crab-state`](rust/crab-state) |
| CEF host, native views, helper | [`rust/crab-cef`](rust/crab-cef) |
| Engine-agnostic browser surface and journey | [`rust/crab-browser-core`](rust/crab-browser-core), [`rust/crab-cef-core`](rust/crab-cef-core) |
| Agent catalogue, policy, grants, endpoint | [`rust/crab-agent`](rust/crab-agent), [`rust/crab-protocol`](rust/crab-protocol) |
| Stdio MCP client for a running endpoint | [`rust/crab-mcp`](rust/crab-mcp) |
| Headless Chromium service | [`rust/crab-headless`](rust/crab-headless) |
| Build and package tooling | [`scripts/`](scripts) |
| Acceptance receipts | [`evidence/`](evidence/README.md) |
| Designs and dated decisions | [`.plan/`](.plan) |

`CRAB_*` environment names and the workspace schema/IDs are compatibility surface while the
Swift-era entrypoints are gone: a workspace written by either reads here, and unsupported or
corrupt data is refused with the file preserved.
