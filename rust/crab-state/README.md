# crab-state

`crab-state` is the first Rust-owned state slice: typed stable IDs, the v7
workspace envelope, window/space/sidebar-item/pane topology, and space/item
selection reducers, plus a bounded atomic v7 file store for disposable profiles.
It does not migrate v1-v6 or implement the complete profile, archive, work-item,
folder, or pane-layout models. Those unported payloads are kept as JSON values or flattened unknown
fields so this slice cannot erase them when it changes selection.

The v7 schema refuses every other version. Item selection is scoped to the
window's current space. If a different pane already shows an item, selection
activates that pane; otherwise it replaces the active pane's item. Invalid or
stale selections return an error without changing the document.

The initial browsing APIs are `WorkspaceDocument::bootstrap_single_tab`,
`open_tab`, `select_item`, `close_tab`, and `update_tab_url`. The read-only
`tabs`, `active_item`, and `current_url` projections read that same owner.
Callers supply stable IDs and the current window ID; this schema has no global
active-window field. `close_tab` mirrors the model reducer and may leave a space
with zero panes; the UI decides whether closing its last visible pane is allowed.
The API is in-memory only and is not full session restoration or a CEF-tab
retention implementation.

`WorkspaceFileStore` is the first bounded persistence slice for disposable
profiles. It reads and writes only v7 envelopes and has no legacy migration.
Before replacing a destination it must decode as valid v7; corrupt, malformed,
and newer-schema bytes are refused untouched. Saves filter `.little` windows,
private-profile spaces/profiles (`isIncognito && !isAgentProfile`), and
unretained agent-profile tabs using the same profile IDs and retention markers
as `BrowserController.persistableWorkspace`. Private work items are also
filtered. The agent profile itself is not treated as a private profile.

The store takes a persistent same-directory `.lock` file and holds Rust's OS
`File::try_lock` for its lifetime. This is a cooperative cross-process lock;
the lock file is intentionally never unlinked. A corrupt primary is never
replaced: `load_or_recover` accepts only caller-named, same-directory recovery
files that decode as v7, switches future saves to that recovery path, and keeps
the original bytes. It does not auto-create a fresh recovery file. Atomic saves
write a unique same-directory temporary file, sync it, rename it, then sync the
directory. A directory-sync error is reported as an uncertain durability
result because rename may already have committed.

Storage contract tests use the sanitized fixture emitted by the actual Swift
v7 `JSONEncoder` as their round-trip and recovery input. Privacy cases extend
that source-derived workspace with values matching `WorkspaceStartupTests`,
`WorkItemTests`, and `BrowserController.persistableWorkspace`; these are test
models, not live captures. Because several v7 submodels remain opaque in Rust,
the store checks the profile and work-item fields required for privacy
classification and refuses records whose privacy linkage cannot be resolved.
Archive entries, folders, and pane-layout payloads remain preserved JSON and
are not yet full Rust codecs.

This is not yet a full durable-workspace port. Profiles, archive/work-item
payloads, folders and pane layouts remain opaque to most reducers; v1-v6
migration, legacy backup discovery policy, real-user profiles, and persistence
of engine sessions/cookies are outside this slice. The store is intended for
an explicitly disposable preview path only.

The crate also exports `resolve_address` for the shared omnibox input rules:
explicit schemes, loopback/local HTTP, dotted-host HTTPS, and DuckDuckGo search
fallback. It returns a URL string plus URL/Search classification; the browser
applies its allowed-scheme policy after resolution. Suggestion ranking, display
formatting, and trust indicators are outside this resolver.

Run from the repository root with the cached toolchain:

```sh
export CARGO_HOME="$PWD/spike/rune-cef/.cache/cargo"
export RUSTUP_HOME="$PWD/spike/rune-cef/.cache/rustup"
export PATH="$CARGO_HOME/bin:$PATH"
rustc +1.99.1 --version
cargo +1.99.1 fmt --manifest-path rust/Cargo.toml --package crab-state -- --check
cargo +1.99.1 check --manifest-path rust/Cargo.toml --package crab-state --locked --offline
cargo +1.99.1 test --manifest-path rust/Cargo.toml --package crab-state --locked --offline
```

Both fixture provenances are documented in `tests/fixtures/README.md`. Neither
is a live or personal workspace capture. This selection/state and disposable
persistence slice does not complete the full U5.1 port or real-profile acceptance.
