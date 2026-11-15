> **Historical snapshot, 2026-11-14.** The sole active execution plan is [MASTER-PLAN.md](MASTER-PLAN.md). This preserves the prior master plan, including its conflicting status claims, task contracts and old next-action lists. Use it for historical detail only; do not dispatch work from it.

> Original body SHA-256: `49c4ec52b8a07c54d57c7da0fc744f3ec055afeeb6d1b0ebb9839e9b7e4b5132`.

# Master plan — closing the evaluation gaps

**Ardia follow-up, 2026-11-11:** the [prioritized adoption queue](#ardia-adoption--prioritized-2026-11-11) below adds measurement integrity, local task fixtures, performance baselines and focused agent-surface improvements. The basic-browser validation gate remains first; only its REL-04 performance work may run alongside that gate.

**Approved design goal, 2026-11-11:** [Harbour design target](.plan/harbour-design-target.md) — the selected dark, neutral-and-blue dual-sidebar browser with visible right-hand chat, compact tactile controls, the Crab mark below native window controls, and a claw-based **Snip** capture → review → attach → Send journey. The exact [mockup is saved in the repo](.plan/design/harbour/approved-dark.html). HAR-1–HAR-6 record the future slices; this approval records the goal, not a completed implementation. The [basic-browser validation gate](.plan/basic-browser-validation.md) remains ahead of redesign/migration/new feature implementation. Iterate one page at a time while refining the design.

Status: in progress, 2026-10-29. Landed since the audit: B1 (CI), B3 (diagnostic logging), B6 (executed test-count gate), E2 (Print), E3 (Save Page as PDF), E4 (full screen re-enabled), E5 (first-run explanation), E6 (archive list), **E7 (Chrome-family bookmark/history import)**, **E8 (profiles with per-profile storage)**, **E9 (folders and space management)**, **E10 (removed unbuilt library extras)**, **E11 (close window)**, **WS-H H1–H5 (page-session model/store, per-page chat and unread bubble, agent page routing, explicit shared context, page-session lifetime)**, **WS-B B4–B5 (opt-in local crash reports, redacted diagnostics export)**, **WS-F F2–F5 decision-independent checks (bundle boundary smoke and threat-model gate)**, **E1 (shared workspace, controller per window, `cmd.newWindow`)**, **E12 (Little Window, empty unimplemented ledger)**, **A3 manifest generator and A4 verified in-app update**, **A5 install page validated locally**, **G10 sandbox-policy exercise and its signing gate**, **B2 release workflow (configured, awaiting A1)**, **WS-G S1–S14** (status sidecar, holder-naming refusal, repl lease, reclaim, `crab doctor`, `get_field`, `set_field`, `list_frames`, frame-addressed reads/actions, measured OOPIF support, full-page screenshots, measured CDP attachment and honest fallback), **WS-I I1–I3 (quoted repl values, `crab status`, read-only observer socket)**, **FIELD-NOTES-12: `read_table` (row-aware reads), `get_page_text` offset/cursor, `href` on link handles, `close_tabs` bulk close, ephemeral agent tabs, `wait_for_content_quiet` + `wait_for_rows` + `navigate wait_for`, the read lease (authority held for in-flight reads), the reserved one-shot CLI slot, and the server-side idle lease (opt-in `CRAB_IDLE_TIMEOUT`, in-flight calls never evicted)**, **per-session named spaces (one space per agent session, titled by its client, `act:tabs(own)` made structural)**.
Basis: code audit + runtime smoke of the 2026-10-28 tree (308 Swift files, 40,798 lines; `swift build`; 1,533 executed tests; `dist/CrabScape.app` 1.0 launched against a scratch support directory and driven through the bundled `crab` CLI).

**Added 2026-10-29:** the session-5 field notes add **WS-G** (agent fallback observability and page-field completeness). Its first phase (S1–S5: a visible holder, a reclaim path, and `crab doctor`) landed on 2026-10-29 and is verified live against a scratch launch; the detail, task contracts, and acceptance evidence are in [`.plan/field-notes-5.md`](.plan/field-notes-5.md). A stale client holding the socket was the one hard blocker in that session that was the browser's fault.

**Added 2026-10-31:** [`FIELD-NOTES-6.md`](FIELD-NOTES-6.md) — two days of real campaign work in NGP VAN and HubSpot, again over CDP because no client attached — adds **WS-I**. Its three reachability gaps are fixed: `crab repl` carries quoted values, so `ask_user question="…"` works; `crab status [--json]` answers "is it running, and who holds it?" without taking the slot; and a second read-only socket lets `crab exec --read-only` inspect the browser while a writer owns the session. Design and stop-condition: [`.plan/read-only-client.md`](.plan/read-only-client.md).

**Added 2026-11-02:** [`FIELD-NOTES-11.md`](FIELD-NOTES-11.md) — the same Drive/Docs job driven entirely through **one-shot `crab exec`** rather than a repl, which exposes a class of failure the repl hides: a menu opened by one call is gone before the next, so no ⋮ interaction can be completed. It also records that ⋮ → `Download` stopped downloading (export URLs work instead), that the row button is clipped until the pane is widened, that Docs bodies are canvas and unreadable as page text, and that `press_key` cannot focus a list row. Asks: menu items returned with the opening click, a `download(url)` verb that returns the path, file ids in the read surface, arbitrary `set_pane_width`, and an explicit canvas-rendered signal from text reads.

**Added 2026-11-02:** [`FIELD-NOTES-12.md`](FIELD-NOTES-12.md) — browser-surface findings from a 57k-row, 124-table extraction. `get_element_handles` caps at 1,000 (100 ten-column rows per read, ~600 reads total); `get_page_text` caps at 32 KB with no offset; four client slots were filled by reconnecting MCP idlers, so every one-shot `crab exec` timed out; postback clicks never reach `settled`; and closing multi-thousand-row tabs live wedged the app, with agent tabs restored after a crash. Asks: a `read_table(selector, offset, limit)` verb, offset on `get_page_text`, LRU/reserved client slots, authority held for in-flight commands, bulk/ephemeral tab close, `href` passthrough on link handles, and a content-quiet signal for postbacks. The client-side workflow (persistent repl, page-URL shortcut, retries, CSV output) is recorded in the LeeFairclough repo, not here.

**Added 2026-11-02:** [`FIELD-NOTES-13.md`](FIELD-NOTES-13.md) — what the surface did when the MCP dropped out mid-job and the work continued through the `crab` CLI. A wedged host still reports `health: healthy` while every call times out (only a restart clears it); `crab repl` never prints results on a pipe because stdout is block-buffered when it is not a TTY; a canonical-mode PTY truncates a command at ~4 kB and quoted values cannot carry `\n`, so a 12 kB model push and a multi-line plain-text field are both undeliverable; every `crab exec` leaves a client registered until the four slots fill; and controls on a narrow pane sit at negative x, where `click` says "covered at its centre" and `click_at` rejects the coordinate. Asks: per-result flushing, slot release on exit, `@file`/length-prefixed arguments, "disabled" split from "covered" and off-viewport named as such, and a live liveness probe in `crab status`.

This file exists to close the gaps between **a working local build** and **a product a stranger can find, install, trust, pay for, and return to**. It is the single backlog for that work. Existing documents remain the reference for engine internals, the agent contract, and the roadmap narrative; this plan does not restate them.

---

## 1. What the audit found

The core loop works: a signed development bundle launches, the agent socket serves 46 tools, and an agent can open a tab, wait for navigation, and read rendered page text. The boundary is real, not aspirational: policy rules, profile scoping, session tokens, loopback-only binding, and digest-only audit logging are implemented and tested.

Everything after "the app works on this machine" is missing or unexercised. The gaps fall into five groups:

| Group | Gap | Severity |
|---|---|---|
| Distribution | The only built artifact is rejected by Gatekeeper; no notarized release, no download, no update feed | P0 |
| Operability | No CI; no structured logging; no crash reporting | P0 |
| Revenue | No purchase, license, trial, entitlement, or account code | P0 decision, P1 build |
| Measurement | No analytics, usage events, retention signals, or activation funnel | P1 |
| Product | ~~3 of 87 commands disabled~~ — the unimplemented ledger is empty; multi-window and Little Window landed; the Library row was removed | Closed |

### 1.1 Gap register

| ID | Gap | Current evidence | Blocking? |
|---|---|---|---|
| G1 | No shippable artifact | `spctl -a -vv dist/CrabScape.app` → `rejected`; signature origin is Apple Development, not Developer ID; `scripts/release.sh` supports signing + notarization but no notarized package exists in `dist/` | Yes |
| G2 | Update channel unconfigured and non-installing | **Code fixed, feed hosting open:** the feed now carries `sha256` and an optional `minimumSupportedVersion`, and **Download & Install** verifies the digest, the bundle identity, the version and the Apple team before an atomic replace and relaunch. `scripts/update-feed.sh` writes the manifest. What remains is an owned HTTPS host and a notarized artifact (A1/A3); a development build with no feed still reports `.notConfigured` rather than guessing a URL. | No for the build; yes for shipping |
| G3 | No CI | No `.github/` or equivalent; gates exist only in `scripts/check.sh` and run when a person remembers | Yes |
| G4 | No runtime observability | Zero `os_log`/`Logger` call sites in `Sources`; no crash reporter; failures surface only in UI state or stderr | Yes |
| G5 | No monetization | No StoreKit, Stripe, license-key, trial, or entitlement path anywhere in `Sources`; Settings has no account or purchase section (`Sources/Features/SettingsView.swift:35-47`) | Decision, then P1 |
| G6 | No usage or retention signal | No analytics/telemetry code; no activation, session, or return-use events | P1 |
| G7 | Command surface incomplete | **Fixed:** `CommandCatalog.unimplemented` is empty and a test asserts it. `cmd.newWindow` and `cmd.newLittleWindow` landed; `cmd.openLibrary` was removed because there is no Library content to show. | Closed |
| G8 | Single window only | **Fixed:** `cmd.newWindow` opens a second AppKit-owned window over the shared workspace (DEC-5 shape 1), and `cmd.newLittleWindow` opens a compact throwaway `.little` window that is never persisted. Full screen targets the controller's own window. | Closed |
| G9 | No archive or library surface | **Archive fixed:** archived tabs list, search, restore and clear. The Library row was removed with E12 rather than left disabled; there is no Easel/Note content for it to show. | Closed |
| G10 | Release runtime policy unverified | **Partially exercised locally:** a bundle with `CrabDistribution=true` and the `release.sh` signing order (framework `Libraries/` first, helpers with the JIT entitlement, then the app) launched with the CEF sandbox on — 0 `sandbox initialization failed`, 0 V8 OOM, page text read, and `release-boundary-smoke.sh` passed under sandbox (`CEF sandbox library and app share team CGS99Q64W8`). The first attempt, signed with `bundle.sh --deep`, failed exactly as feared (`mapping process and mapped file … different Team IDs`), so the boundary smoke now refuses a distribution bundle whose sandbox library is not signed by the app's team. Signing **all four** `Libraries/` Mach-O files (not only `libcef_sandbox.dylib`) also cleared the GPU-process load failures seen in the first run; the fully signed bundle passed the boundary and install-page smokes. Still unverified on a clean Mac / notarized artifact. | P0 (with G1) |
| G11 | Test-gate count drift (fixed) | A commented-out `@Test` was counted as a declaration, so the declared total ran one ahead of the suite. `scripts/check.sh` now reads the executed XCTest + swift-testing totals, and `scripts/test-count.sh` anchors `@Test` to the start of a line | Fixed |
| G12 | Zero-friction install path for a stranger | The app now explains the two-profile model on a blank first run (E5), and agent setup, MCP configuration copy, and connection checks are built (`Sources/Features/AgentSetupClient.swift:5`, `Sources/Features/AgentMCPConfiguration.swift:39`). The repository still has no install or trust surface | P1 (follows G1) |

Severity meaning: **P0** blocks any public release; **P1** blocks a paid or repeatable release; **P2** is product depth that can follow a first release.

---

## 2. Decisions required before build

These are product decisions, not engineering tasks. Each needs a written answer, because each one changes the work below.

| ID | Decision | Options | Consequence |
|---|---|---|---|
| DEC-1 | Distribution channel | Developer ID direct download vs Mac App Store | Direct keeps the current CEF/sandbox arrangement and custom feed. App Store requires sandbox validation, CEF helper review, and removes the custom update path. |
| DEC-2 | Price and packaging | Free, one-time license, or subscription; free tier limits | Determines whether G5 needs a license server, StoreKit, or a signed offline license file |
| DEC-3 | Telemetry posture | None; opt-in crash only; opt-in crash + coarse usage | Determines G6 scope and the privacy copy. The product's trust story argues for opt-in, content-free events. |
| DEC-4 | Update mechanism | Custom feed + manual download vs in-app download/install | The current code checks a feed and opens a URL. A real update path needs download, signature verification, install, and relaunch. |
| DEC-5 | Multi-window semantics | **Answered 2026-10-29:** one shared workspace, one controller per window; a new window starts with an empty space in the same profile. | `WorkspaceDocument` is the single owner; `WindowRegistry` owns the controllers and AppKit windows. |

Recommended defaults, to keep the plan moving: direct Developer ID distribution, one-time paid license with a free trial, opt-in crash + coarse usage, in-app update download with signature verification, and one shared workspace with one controller per window.

### 2.1 Ownership

The plan failed its own M0 criterion — "every decision has a written answer and an owner" — because it named dependencies but no people. The split below is the default; change a row if the role is wrong.

| Work | Owner | What that owner must do |
|---|---|---|
| Code: B, E, F | Coding agent | Land and verify the workstream; no human gate except the decisions below |
| A1, A2, A5 | Repo owner / release engineer | Install a Developer ID Application certificate, create a `notarytool` profile, and publish the first signed build |
| A3, A4, A6 | Coding agent, after A1 | Publish the feed, verify signatures, implement install and rollback |
| C1 | Repo owner | Choose the commercial model (DEC-2) |
| C2–C5 | Coding agent, after C1 | License activation, purchase UI, one gate, refund runbook |
| D1–D5 | Coding agent, after DEC-3 | Event schema, opt-in telemetry, funnel, retention, privacy statement |
| DEC-1–DEC-5 | Repo owner | Answer the five decisions; the recommended defaults are above |

Anything in the table without a named person is still unowned. With E6–E11 landed and DEC-5 answered, WS-E is complete; A1 remains gated on the certificate and notary profile.

---

## 3. Workstreams and ordered backlog

### WS-A — Release and distribution (P0)

**Outcome:** a stranger on a clean Mac can install a notarized build and receive updates.

| ID | Task | Acceptance | Depends |
|---|---|---|---|
| A1 | Exercise `scripts/release.sh --notarize` with a real Developer ID identity and notary profile | **Failure paths verified, success path blocked:** `--preflight` was dry-run on this machine and refused each bad input before building — missing identity, `-` (ad-hoc), the installed Apple Development identity, `v0.2` and build `0` — with the messages recorded in `SIGNING.md`. `--package`/`--notarize` still need the Developer ID certificate and notary profile, so no `dist/CrabScape-<version>.zip` exists and `spctl` still says `rejected` for the local build. | DEC-1, G10 |
| A2 | Verify the distribution runtime policy (`CrabDistribution`, sandbox/keychain choice, CEF helper entitlements) on a clean user account or clean Mac | **Locally exercised, clean-Mac pass still open:** with `CrabDistribution=true` and the full release signing order (every Mach-O in the framework's `Libraries/`, then the framework, helpers with JIT entitlements, clients, app), the app launched with sandbox on: 0 sandbox-init failures, 0 V8 OOM, 0 GL load failures, 0 GPU exits, page text read (1301 bytes). It passed the full boundary smoke, and `install-page-smoke.sh` passed twice against the same distribution bundle — first run, doctor, capabilities, the page loop, the named holder, reclaim and quit. The earlier GPU failure was an incomplete-signing artifact in the test, not the product. A clean user account is still required for the acceptance above. | A1 |
| A3 | Publish an HTTPS update feed and a release manifest | **Manifest and check half done:** `scripts/update-feed.sh` writes `version`, `downloadURL`, `sha256`, `notes` and `minimumSupportedVersion`, validates HTTPS and the digest, and `CRAB_UPDATE_FEED_URL` is injected by `release.sh`/`bundle.sh`. **Verified live over HTTPS** with a bundle built against a public JSON endpoint: `CRAB_UPDATE_CHECK_SMOKE=1` printed `UPDATE-CHECK status=Version 9.9.9 is available. version=9.9.9`, so the panel reports the feed rather than `.notConfigured`. **Open:** an owned HTTPS host and a published feed for the real archive, which needs A1's credentials. | A1, DEC-4 |
| A4 | Implement update download + verification + install | **Done locally, to the recommended DEC-4 default:** the downloader refuses a non-HTTPS URL or redirect, a missing digest, an oversized archive and a digest mismatch; the installer unpacks with `ditto`, requires exactly one `.app`, this bundle identifier, a newer version, and a signature satisfying `identifier … and anchor apple generic and certificate leaf[subject.OU] = <team>`, then replaces the bundle atomically and relaunches with `open -n`. A feed without a digest still only offers the download page. Tests: `BrowserUpdateInstallTests`. **Verified live:** a 1.0 bundle installed a signed 1.0.1 archive in place (`UPDATE-STAGE version=1.0.1 team=CGS99Q64W8`, then `UPDATE-INSTALLED`), the installed signature still verified and no staging files survived; an ad-hoc 1.0.2 archive was refused (`signature is not valid`) with 1.0.1 still installed; a real HTTPS download with a wrong digest was refused (`does not match the published digest`), and a real HTTPS download whose bytes matched the published digest was accepted (`DOWNLOAD-ACCEPTED bytes=5 sha256=2cf24dba…`). With the relaunch step enabled, the old process quit and a new instance of the replaced bundle came up (`agent-status.json` host pid `36006`, started after the old one exited) with the on-disk version at 1.0.1. The Developer ID/notarized pass remains A1. | A3, DEC-4 |
| A5 | Publish install and first-run instructions for a stranger | **Drafted and validated against a local release build:** [`INSTALL.md`](INSTALL.md) covers the source build and the release path, the Gatekeeper difference between a development and a notarized build, first run and the two profiles, connecting one agent (a bundled-CLI act loop with no client at all, then the Claude Desktop/Cursor/Codex config), updates, troubleshooting including `crab doctor` exit codes, and uninstall. Every command in it was run against `dist/CrabScape-Install.app` on macOS 14.5: `doctor` reported a healthy pid/socket/mode-0600 status, `capabilities` reported 50 tools at the time (68 since, per the threat-model review — the catalogue grew by `close_tabs`, `wait_for_content_quiet` and `wait_for_rows`), `open_tab` → `list_tabs` → `wait_for_navigation` → `get_page_text` returned the example.com text, and a fresh support directory held the `Personal`/`Agent` spaces with no `settings.json`. The troubleshooting section was exercised too: `doctor` returned `0` healthy, `1` with no browser, `2` naming a live `crab repl` holder, and `3` with the status file removed; `doctor --reclaim --yes` freed the slot and the next `exec capabilities` succeeded. The whole walk is now a gate, `scripts/install-page-smoke.sh`, which passes against a fresh release bundle. **Open:** the published-artifact half needs A1, so a stranger cannot yet download it. | A1, A2 |
| A6 | Add a rollback path | **Done at the feed level:** the app refuses a downgrade by design (a served old-but-validly-signed release must not walk someone back to a known vulnerability), `minimumSupportedVersion` marks an update as required without hiding its button, and the runbook in `SIGNING.md` covers supersede, force, and withdraw-before-fix. **Open:** an actual supersession needs a published feed (A3). | A3 |

**Out of scope:** App Store packaging unless DEC-1 selects it; auto-update without user action.

**Landed 2026-10-29 (A3 manifest half, A4):** the feed schema gained `sha256` and
`minimumSupportedVersion`; `scripts/update-feed.sh` writes and self-checks the manifest;
`BrowserUpdateInstall.swift` downloads over HTTPS with redirect refusal, streams the digest, caps the
size, unpacks with `ditto`, checks one app / identifier / newer version / Apple team, replaces the
bundle with `replaceItemAt` and relaunches with `open -n`. **Measured:** a 1.0 debug bundle installed
a signed 1.0.1 archive in place and its signature still verified; an ad-hoc 1.0.2 archive was refused
with the old version intact; a real HTTPS download with a wrong digest was refused. A build below the feed's
`minimumSupportedVersion` is still offered the release and marked **required** in the panel — the
first implementation threw instead, which told the person to update with no button to do it. The
remaining A3 work is a hosted feed and a Developer ID artifact, both gated on A1.

### WS-B — Operability baseline (P0)

**Outcome:** regressions are caught before release, and failures are diagnosable after release.

| ID | Task | Acceptance | Depends |
|---|---|---|---|
| B1 | Add CI that runs `scripts/check.sh` on every push and pull request | A failing test, seam violation, or ambush fixture fails the pipeline; green run is required to merge | None |
| B2 | Add the release pipeline to CI (manual dispatch, signed artifacts) | **Configured, not yet exercised:** `.github/workflows/release.yml` runs on a `v*` tag or manual dispatch, imports the Developer ID certificate into a temporary keychain, stores notary credentials, runs `release.sh --notarize`, re-checks `spctl`/`stapler`/`codesign`, and uploads the zip, manifest and notarization result. It cannot be called done until a green run exists, which needs the A1 secrets. | A1 |
| B3 | Add structured logging behind one facade (`Logger`/`os_log` categories), no page text or URLs by default | Logs cover launch, engine lifecycle, agent session lifecycle, policy denials, workspace save/recovery, and update flow; a test asserts page-derived fields are absent | None |
| B4 | Add opt-in crash reporting with symbolication | **Done locally, opt-in:** the next launch reads the OS `.ips` report and keeps only app version, build, OS, exception/signal and the faulting thread's symbolized frames. Nothing is uploaded; remote delivery remains DEC-3. Tests: `CrashReportTests`. |
| B5 | Add a diagnostics export for support | **Done:** `Export Diagnostics…` writes a zip with versions, redacted settings (counts/booleans only), recent `os_log` lines, agent-session summary and local crash reports. Tests: `DiagnosticsExportTests`. |
| B6 | Reconcile the test-count gate with executed tests | The gate reads the executed count or the declared count matches execution; the mismatch is impossible to reintroduce | G11 |

**Out of scope:** hosted log aggregation unless DEC-3 selects it; performance tracing.

### WS-C — Monetization and entitlement (P0 decision, P1 build)

**Outcome:** a person can buy, activate, and restore the product without a support ticket.

| ID | Task | Acceptance | Depends |
|---|---|---|---|
| C1 | Pick the commercial model and write it down (DEC-2) | A one-page decision records price, trial, limits, refunds, and what is gated | None |
| C2 | Implement license activation, storage, and offline validation | A valid license unlocks the paid surface after relaunch and offline; an expired or tampered license fails closed with an actionable message | C1, DEC-2 |
| C3 | Add purchase and restore UI in Settings | Settings shows plan, activation state, purchase, restore, and deactivation; no dead ends | C2 |
| C4 | Gate the paid surface at a single point | One entitlement check drives the gate; tests prove every gated path is closed without a license and open with one | C2 |
| C5 | Add refund/chargeback handling and support runbook | A revoked license fails closed; the runbook names the operator action | C2 |

**Constraint:** do not gate the browser's core browsing or the agent safety boundary. Gate product capability (for example, concurrent agent sessions, work review retention, or multi-window), not security.

### WS-D — Measurement and retention (P1)

**Outcome:** the team can answer "do people install, activate, use the agent loop, and come back?" without collecting page content.

| ID | Task | Acceptance | Depends |
|---|---|---|---|
| D1 | Define the event schema (install, first launch, agent connected, first tool call, first shared tab, first work review, second-day return, update applied) | Schema is documented and reviewed; every event has a purpose | DEC-3 |
| D2 | Implement opt-in, content-free telemetry with a local buffer and a kill switch | Events contain no URLs, titles, page text, or search queries; disabling telemetry stops collection and delivery; a test asserts forbidden fields never encode | DEC-3 |
| D3 | Add an activation funnel dashboard or query | The funnel shows install → agent connected → first successful tool call → first review | D2 |
| D4 | Add retention and crash-free-session reporting | Weekly cohorts and crash-free rate are visible with a documented definition | B4, D2 |
| D5 | Publish a privacy statement that matches the schema | The statement lists every field collected, retention, and the opt-out | D2 |

**Out of scope:** session replay, page-content analytics, advertising identifiers.

### WS-E — Product completeness (P1/P2)

**Outcome:** the app behaves like a browser a person can live in, not a single-window demo.

#### P1 — must land before a paid release

| ID | Task | Acceptance | Depends |
|---|---|---|---|
| E1 | Implement `cmd.newWindow` with the window ownership model chosen in DEC-5 | **Done (DEC-5 shape 1):** one shared `WorkspaceDocument`, one `BrowserController` per window, AppKit-owned windows. A new window gets an empty space in the same profile **and its own agent space**; each window keeps its own active space/pane; both persist and restore; `list_windows` reports both; closing one leaves the other. The agent seams (`actionPerformer`, `pageReader`, `pageActor`, `navigationObserver`, `tabObserver`) are the **registry**, resolving item → window → controller, so a read or action on a tab in the non-key window reaches the controller that owns it; one shared `AgentActivityModel` makes the session visible to that controller; every window reports events through the registry. Closing a window with a live browser no longer crashes: the registry owns the `NSWindow` and sets `isReleasedWhenClosed = false`, so AppKit does not double-release it during CEF view teardown (measured `EXC_BAD_ACCESS` before, clean red-button close and last-window quit after). The agent menu bar is a projection of the registry — the label reads the shared `AgentActivityModel` and every action resolves to the live key controller — so closing the first window leaves it working. `HistoryStore`, `DownloadStore` and `BrowserSettings` are each owned by one shared observable box (`SharedHistory`, `SharedDownloads`, `SharedSettings`), so a visit, download or setting changed in one window is the one the other sees; the blocklist is compiled once by the settings box. Tests: `WindowRegistryTests`. The notarized-artifact pass remains A1. | DEC-5, G8 |
| E2 | Implement Print via CEF's print path | Print opens the system panel; cancel leaves the page unchanged; a test covers the command's enabled state | None |
| E3 | Implement Save Page As | Save writes the page (format chosen by the command) to the chosen location; failure produces a visible error, not a silent no-op | None |
| E4 | Fix the full-screen window-count bug and re-enable `cmd.toggleFullScreen` | Done: entering and leaving full screen keeps one window and one controller; `FullScreenSmoke` reports `1/1/1` with the same window visible; `FullScreenGuard` is deleted | G8 |
| E5 | Make first-run state explicit | Done: a blank workspace with no history shows an inline card naming Personal and Agent; `Set up an agent` opens the section's setup; dismissal persists in settings. | G12 |

**Landed 2026-10-28/29:** E2 (`Print…`, ⌘P), E3 (`Save Page as PDF…`, ⌘S), E4 (`Toggle Full Screen`, ⌃⌘F), E5 (first-run explanation), and E6 (archive list). Print and PDF are recorded against the fake tab; full screen is bound to the controller's `hostWindow` instead of `NSApp.keyWindow`, and the live `FullScreenSmoke` reports `before/during/after = 1/1/1` with the same window visible. The first-run card is state-driven and its dismissal is persisted in `settings.hasSeenWelcome`; the archive overlay lists, searches, restores, and clears closed tabs, with clear behind a confirmation.

#### P2 — after the first release

| ID | Task | Acceptance |
|---|---|---|
| E6 | Archive and library view (`cmd.viewArchive`, `cmd.clearArchive`) | **Done:** archived tabs are listable, searchable, restorable, and clearable. `cmd.openLibrary` was removed with E12 — there is no Library content to show. |
| E7 | Import from another browser (`cmd.importFromBrowser`) | **Done:** Chrome/Chromium/Brave/Edge bookmarks + history, a dry-run preview with duplicate counts, and an apply path that only adds new URLs. Tests: `BrowserImportTests`, `BrowserImportApplyTests`. |
| E8 | Profiles (`cmd.newProfile`, `cmd.changeProfile`) | **Done:** create/switch profiles; each new profile has a stable `storageID` and its own engine request context; switching selects a space in that profile rather than relabelling the current one. Tests: `ProfileSwitchingTests`, `alignProfiles` storage-identity test. |
| E9 | Folders and space management (`cmd.newFolder`, `cmd.manageSpaces`, `cmd.renameSpace`, `cmd.collapseAllFolders`, `cmd.expandAllFolders`) | **Done:** folders group existing tier items without duplicating them; collapse/expand and folder membership persist; spaces can be renamed and reordered; tests in `SidebarFolderTests` and `SidebarOrganisationTests`. |
| E10 | Library extras (`cmd.newBoost`, `cmd.boostGallery`, `cmd.viewBoosts`, `cmd.newNote`, `cmd.newEasel`, `cmd.editSpaceTheme`) | **Done by removal:** no boost model/editor/gallery and no note/easel editor exist, so all six entries left the catalogue and the roadmap. `CommandRegistryTests` proves they are absent from menus, palette and the unimplemented ledger. |
| E11 | `cmd.closeWindow` | **Done:** closes only the controller’s window; with another window it archives that window’s tabs and leaves the rest running; as the last window it asks the app to quit rather than stranding a windowless app. Tests: `WindowCloseTests`. |
| E12 | `cmd.newLittleWindow` and an empty unimplemented ledger | **Done:** ⌥⌘N opens a `.little` window — one space in the current profile, 520×680, sidebar hidden, no agent space. It is never written to the workspace and never restored, so a peek cannot become a surprise window at launch; closing it archives its tab. `cmd.openLibrary` was removed (no Library content exists), leaving `CommandCatalog.unimplemented` empty with a test that keeps it honest. Tests: `WindowRegistryTests` (compact size, persistence, close), `CommandRegistryTests`. **Verified live** on a debug bundle: `LITTLE-WINDOW mode=little size=520x680 sidebar=false windows=2`; System Events reported the frame as 520×708 beside the normal 1280×828; `list_windows` showed both while `workspace.json` held only the normal window; closing the little window left the app running with one window; a relaunch restored only the normal one. |

**Rule:** every command in `CommandCatalog.unimplemented` must either have an owner and a milestone here, or be removed. A permanent "not built yet" menu item is debt. **The ledger is now empty**, and `testUnimplementedLedgerIsEmpty` fails if a new entry is added without this plan naming it.

### WS-F — Security and trust for strangers (P0/P1)

**Outcome:** the safety properties the code already enforces are verified on the artifact a stranger installs, not only in tests.

| ID | Task | Acceptance | Depends |
|---|---|---|---|
| F1 | Decide and document sandbox posture (DEC-1) | The release artifact's entitlements and runtime policy match the decision; the decision records why | DEC-1 |
| F2 | Verify the agent boundary on the release artifact | **Decision-independent checks done on the bundle:** `scripts/release-boundary-smoke.sh` proves tier-2 and CDP off by default, the listener is loopback-only, tokenless/bad-token HTTP is 401, and `file:` navigation is refused. It now also refuses a `CrabDistribution` bundle whose `libcef_sandbox.dylib` is not signed by the app's team (the failure that stops the renderer sandbox), and the full smoke passes on a locally sandboxed bundle. The same script runs again on the signed candidate and the stapled artifact; a notarized run still needs A1. | A1 |
| F3 | Verify per-profile isolation end to end | **Partial, decision-independent:** the boundary smoke proves an agent session is refused a personal-profile tab; explicit sharing and disconnect expiry are covered by `CooperationAuthorityTests`. The full notarized-artifact pass remains A1. | A1 |
| F4 | Verify audit and token properties | **Decision-independent checks done:** the boundary smoke proves the audit holds digests and no page text/URL, and the bearer token is absent from discovery, status and audit; session caps/rate limits are covered by `AgentHTTPBoundaryTests`. The notarized-artifact pass remains A1. | A1, B3 |
| F5 | Add a threat-model review gate to releases | **Done:** `RELEASE-THREAT-MODEL.md` plus `scripts/release-threat-review.sh` fail on a new tool, entitlement, route, network-capable source file or persisted product file until the review names it. It runs in `check.sh` and in `release.sh` preflight. | A1 |

### WS-G — Agent fallback and page-field completeness (P0/P1)

**Outcome:** a client can find out who holds the agent socket and reclaim it; an agent can read and
write a form field (including a hidden model field) and read inside a frame without leaving the
surface; a screenshot can show the whole document; and when someone drives the browser over CDP, the
person and the agent are both told that the actions are unmediated and unaudited.

Basis: [`FIELD-NOTES-5.md`](FIELD-NOTES-5.md); detail in [`.plan/field-notes-5.md`](.plan/field-notes-5.md).
This is the first workstream aimed at the *agent's* legibility rather than the product's distribution
or completeness. It is ordered so the socket blocker is removed before any new page authority is added.

| ID | Task | Acceptance | Depends |
|---|---|---|---|
| S1 | Publish `agent-status.json` with host, listener, stdio holder (peer pid/executable/start), HTTP sessions, CDP state; update on accept/initialize/disconnect | Status round-trips with and without a client; missing file reads as `status_unavailable`, not "no client"; mode `0600`; peer identity is kernel-reported | None |
| S2 | Make the single-client refusal name the holder: client name, pid, executable, connect age, last request, socket path | A second `crab exec` against a live `crab repl` names the holder on the first attempt; an older build still gets today's message | S1 |
| S3 | Give `crab repl` a lease and stdin liveness: refuse a FIFO with no writer, exit on EOF, idle timeout (default 60 min) | FIFO-with-no-writer refuses before connecting; a 2-second test timeout frees the slot; `crab-mcp` is exempt | None |
| S4 | Add explicit reclaim: `crab doctor --reclaim [--yes]` | Kills only a confirmed `crab`/`crab-mcp` holder, never the browser; the next `crab exec` succeeds; a non-`crab` pid is untouched | S1, S2 |
| S5 | Add `crab doctor [--json]` that reads discovery + status without taking the slot | Four states (no app, app/no client, app/repl, app/repl+CDP) produce correct reports and exit codes `0/1/2/3`; `crab exec` immediately after doctor succeeds | S1 |
| S6 | Add `get_field` (`read:page`): one field's value, type, length, truncation, checked/selected; refuse password and file inputs; exact-one-match | 15 KB hidden textarea returns exact bytes; truncation reports full length; ambiguous selector names the count; password refused | None |
| S7 | Add `set_field` (`act:page`): write value, dispatch `input`/`change`, read back and report `verified`; audit selector + SHA-256 of value, never the value | Round-trip through `get_field` is byte-identical; listeners fire once per event type; a page that rewrites the field yields `verified: false`; audit contains digest, not value | S6 |
| S8 | Add `list_frames` (`read:page`): id, parent, name, url, `is_main`, `is_same_origin_as_top` | Same-origin and cross-origin iframe fixture lists all documents with correct parentage; navigation replaces the id | None |
| S9 | Add optional `frame_id` to page reads and field verbs; handle records carry their frame; `noSuchFrame` on stale ids; omit = top frame | Frame text differs from top text; frame handle clicks arrive in the frame; omitting `frame_id` is byte-identical to today; frame `click_at`/`screenshot` are explicitly deferred | S8 |
| S10 | Measure whether a cross-origin OOPIF appears in CEF's frame tree and is script-reachable; freeze frame/handle identity if it passes; document the limit if it fails | A written pass/fail against the pinned CEF; tests assert only what was observed; `AGENT-SURFACE.md` does not overclaim | S8, S9 |
| S11 | Add `full_page` to `screenshot`: metrics override from layout metrics, restore in `defer`, clamp height, report `page_height`/`captured_height`/`is_truncated` | A 3× viewport fixture returns taller; default unchanged; 30 000 px fixture is clamped and marked; override cleared after success and timeout | None |
| S12 | Measure CDP attachment detection (CEF observer or loopback TCP table); `detection: unavailable` is a valid answer | A connected client is seen within 10 s, or the state is `unavailable`; no guess and no all-clear | None |
| S13 | Surface the honest fallback: person-facing warning states (CDP on, client attached, MCP also connected, detection unavailable) and `capabilities.unmediated_devtools` for agents | Four states produce four correct strings; warning is not permanently dismissible; `audited: false` whenever CDP is on; no false "none attached" | S1, S12 |
| S14 | Update contracts and gates in the same change: `AGENT-SURFACE.md`, README document table, `ToolCatalogTests`, `PolicyEngineTests`, `AgentVerbSurfaceTests`, `AuditLogTests`, discovery/CLI/page tests, and a VAN-shaped surface-only fixture | `./scripts/check.sh` passes with the updated executed count; create/read/write/verify/delete completes without CDP except S10's measured case | All |

**Landed 2026-10-29 (S1–S14):** `agent-status.json` is written `0600` and atomically, with the host pid/start, listener socket/mode/inode, the stdio holder (kernel-reported peer pid/executable/start, connect time, last request, capabilities, read-only), HTTP sessions, and CDP state. A second `crab` names the holder on the first attempt; an older build keeps the generic message. `crab repl` has a 60-minute default lease (`--idle-timeout`, `--no-idle-timeout`), refuses a FIFO with no writer before connecting, and exits on EOF. `crab doctor [--json]` reads both files without connecting and returns `0/1/2/3`; `crab doctor --reclaim [--yes]` signals only a confirmed `crab`/`crab-mcp` holder. `get_field` reads exactly one field (including a hidden 15 KB model) with password/file refusal and honest truncation; `set_field` writes it, dispatches `input`/`change`, and reports `verified` from the DOM read-back. `list_frames` enumerates the tree; the page reads, `wait_for_selector`, `get_field` and `set_field` accept `frame_id`; handles carry their frame and clicks add the measured parent-chain offset. **OOPIF measured on the pinned CEF: a cross-origin iframe appears in `get_frame_identifiers`, is script-reachable, and its field read/write and handle click all work.** `screenshot` accepts `full_page`; it measures the document, overrides the device metrics, captures, and restores the override in every exit path, reporting `page_height`, `captured_height` and `is_truncated` (clamped at 16 000 CSS px). The audit record carries the selector and a SHA-256 of the value, never the value. CDP attachment is measured from the kernel TCP table (0/1/0 across a client connect/disconnect); the Agent section states the four unmediated states and `capabilities.unmediated_devtools` carries `audited: false` whenever CDP is on. Verified live against a scratch bundle: healthy `0`, held `2`, reclaim frees the slot, the next `crab exec` succeeds, and the cross-origin frame probe passes, and the VAN-shaped surface-only fixture completes create/read/write/verify/delete without CDP. `./scripts/check.sh` passes with 1,680 executed tests (787 XCTest + 893 swift-testing).

**Out of scope:** a generic `execute_javascript`; CDP enablement by default; auditing CDP actions;
`set_field` on `contenteditable` in v1; frame screenshots; a host-side TTL for `crab-mcp`.

### WS-H — Per-page sessions and shared context (P1)

**Outcome:** each page has its own durable chat thread, and context from another page is shared
explicitly through the browser — not inferred from what an agent happened to read, and not lost when
a one-shot transport disconnects.

Basis and detail: [`.plan/page-sessions.md`](.plan/page-sessions.md). The model is a `PageSession`
(`ps_…`) bound to a tab, distinct from the transport session (`as_…`). P1–P5 are ordered so the
store and routing exist before the UI, and the reclaim-policy change (page-session tabs persist across
a transport disconnect) is last and explicit. Open decisions: DEC-6 (new tab starts a chat?), DEC-7
(question with no attached transport), DEC-8 (thread survives navigation).

| ID | Task | Acceptance |
|---|---|---|
| H1 | `PageSession` model + store migration | **Done:** `PageSession`, `SharedPageContext`, `PageSessionStore` and `PageSessionRouter`; old conversation records decode without page metadata; private sessions and private shares never persist; routing tests prove one page per transport and tab-mismatch refusal. Tests: `PageSessionTests`. |
| H2 | Per-page chat panel and unread bubble | **Done:** selecting a tab activates its page session's conversation, so the existing Agent work panel is the page's thread; a bubble shows unread answers per tab and opens that page's chat. Tests: `PageChatTests` (two tabs, separate threads, per-page unread). |
| H3 | Agent page-session routing | **Done:** `select_page_session` binds a transport by `ps_`/`si_`/`tb_` id, or by an addressed `pt_` request for excerpt-only chat without browser access; `get_person_turns` and `answer_turn` refuse `noPageSession` and see only that page's conversation; a turn from another page is `wrongConversation`; `ask_user` is tagged with the served page and `submit_work` defaults to its tab. Tests: `PageSessionRoutingTests`, `PageSessionTransportTests`. |
| H4 | Explicit share/remove context | **Done:** the panel shares the active page's rendered text into the chat and lists shared snapshots; a navigation marks them stale; removal is explicit; the audit records the action and ids, never the text. Tests: `PageContextShareTests`, `PageContextAuditTests`. |
| H5 | Page-session reclaim policy | **Done:** a transport disconnect detaches its page sessions and drops its tab attribution without closing anything; a later session reads the same tab; a person close still archives; an explicit page-session close remains `agentReclaimTabs`. Tests: `PageSessionLifetimeTests`. |

### WS-I — Field-session reachability (P1)

**Outcome:** an agent that holds the single client slot can still ask the person a natural question
and check whether the browser is alive — without ending the session it is diagnosing.

Basis: [`FIELD-NOTES-6.md`](FIELD-NOTES-6.md); detail in [`.plan/field-notes-6.md`](.plan/field-notes-6.md).
Session 6 repeated session 5's N1/N2/N3/N4/N5 with a second day of evidence, which is the argument
for fixing them rather than annotating them again.

| ID | Task | Acceptance |
|---|---|---|
| I1 | Let `crab repl` carry quoted values | **Done:** `CLIArguments.tokenize` accepts single/double quotes, escapes and empty quoted values; the repl uses it and `replHelp` shows `ask_user question="…"`. Tests: `CLIArgumentsTests`. Live: `search_history query="hello world"` returned `"query" : "hello world"` instead of `Argument 'is' is not key=value`. |
| I2 | Add `crab status [--json]` | **Done:** one screen with health, browser pid/start age, socket path/mode, holder name/pid, CDP address/port, and a repair line only when unhealthy. Reads the same files as `doctor`, never opens the socket, same `0/1/2/3` exit codes. Tests: `AgentStatusTests`. |
| I3 | A read-only second client | **Done:** the host binds `agent.sock.read` beside the writer (published as `readOnlySocketPath`, mode `0600`, one observer), with a session fixed at accept to `SessionGrant.observer` (`read:sidebar` + `read:page`, none of the mutating set). `crab exec --read-only` and `crab repl --read-only` attach there; `crab status` names it as `reader:`. The writer's accept path and one-writer rule are unchanged, and an observer never merges person approvals. `PolicyEngineTests` proves every mutating tool is denied before dispatch; live on a scratch bundle a reader ran `list_tabs` while a writer repl held the slot, `open_tab` was denied with `needs 'act:tabs(own)'`, status named both, a reader alone reported healthy (`doctor` 0), and killing the writer left the reader working. Gate: `scripts/read-only-smoke.sh`. Design and stop-condition: [`.plan/read-only-client.md`](.plan/read-only-client.md). |
| I4 | Site account identity in `get_active_context` | **Deferred:** "which portal is this tab?" is site-specific, and a guessed identity is worse than none (acting in the wrong ad account). Needs a declared provider or page-declared marker, not a heuristic. |
| I5 | Make the built frame/full-page verbs discoverable | **Done by evidence:** `frame-smoke.sh` and `fullpage-smoke.sh` pass on the current bundle (3 frames with correct parentage and a cross-origin field write; 2100 px captured at 2121, 30 000 px clamped to 16 000 and marked truncated). Session 6's N2/N6 were an older bundle, not a missing verb. |

---

## 4. Sequence

```
DEC-1–DEC-5 decisions
      │
      ├─► WS-A: A1 → A2 → A3 → A4 → A5/A6
      │
      ├─► WS-B: B1 → B3 → B4 → B5 → B6 → B2
      │
      ├─► WS-C: C1 → C2 → C3 → C4 → C5
      │
      └─► WS-D: D1 → D2 → D3 → D4 → D5        (needs B4; no dependency on A)
                                    │
WS-E: E1 after DEC-5 and A1 (it changes the release surface); E2–E6 landed; E7–E11 after first release
WS-F: F1–F5 run alongside A1–A4; F2–F4 are release gates
WS-I: I1–I2 landed with session 6; I3 is a design and I4 is deferred (no release dependency).
WS-G: S1–S5 first (the socket blocker and doctor belong with M1 operability);
      S6–S11 alongside M3 (surface completeness, no release dependency);
      S12–S14 before any release that documents CDP (honesty about the fallback)
```

### Milestones

| Milestone | Contents | Exit criterion |
|---|---|---|
| M0 — Decisions | DEC-1–DEC-5, C1, F1 | Every decision has a written answer and an owner |
| M1 — Shippable | A1, A2, B1, B3, F1–F4 | A notarized app installs and runs on a clean Mac; CI enforces the gates; logs and boundary checks are present |
| M2 — Updatable | A3, A4, A5, A6, B2 | An installed copy detects, verifies, and applies an update |
| M3 — Sellable | C2–C5, E1–E5 | A stranger can buy, activate, use two windows, print, and save; Settings has no dead purchase path |
| M4 — Measurable | B4, B5, D1–D5 | Activation and retention are visible, and the privacy statement matches the payload |
| M5 — Complete | E6–E12, B6 | No unowned disabled commands; archive/import are built and the Library row is deleted |

**First release gate:** M1 + M2 + M3. M4 and M5 can follow the first paying release, but M4 should precede any paid marketing push.

---

## 5. Verification

The plan is done when these can be run by someone who did not write the code. Each is a release-gate command, not a checklist item.

| Check | Command / evidence | Pass condition |
|---|---|---|
| Build and gates | `./scripts/check.sh` | Seam, ambush fixtures, build, tests all pass |
| Local acceptance | `CRAB_BUNDLE=dist/CrabScape.app ./scripts/local-smoke.sh` | Doctor states, field verbs, VAN surface, frames, full page, install page, read-only observer, CDP honesty and the release boundary all pass against one bundle |
| Test suite | `swift test` | 0 failures; executed count matches the gate's number |
| Notarization | `scripts/release.sh --notarize` with real credentials | `spctl` accepted; stapler valid |
| Clean install | Fresh user account or clean Mac | Launch, render, agent connect, quit |
| Install page | `CRAB_BUNDLE=dist/CrabScape.app ./scripts/install-page-smoke.sh` | Prints `INSTALL PAGE PASSED`: a fresh workspace has Default/Agent and no settings.json, `doctor` is healthy (0), `capabilities` lists 55 tools, `open_tab` → `wait_for_navigation` → `get_page_text` returns the page, a repl attaches and a second `exec` works alongside it, `doctor` reports `clients: 1/4`, reclaim frees the slot, and the app quits |
| Two-window close | `CRAB_NEW_WINDOW=1 dist/CrabScape-MultiWindow.app/Contents/MacOS/CrabApp`, red-button close one window, then the other | The first close leaves the app and the other window running; the menu-bar extra still opens and its Pause/Resume action reaches the surviving controller (`crab exec get_cooperation`); the last close quits with exit `0`; a tab in the surviving window still reads over the agent surface |
| Shared stores | `CRAB_SHARED_STORES_SMOKE=1 dist/CrabScape-MultiWindow.app/Contents/MacOS/CrabApp`; `swift test --filter WindowRegistryTests` | The smoke prints `SHARED-STORES … shared=true`; the tests prove a visit and a download recorded in the second window are read from the first |
| Little Window | ⌥⌘N in a running build, then quit and relaunch | A 520×680 window opens with no sidebar; the peek is gone after relaunch while normal windows return; closing it archives its tab and leaves the other window running |
| Update | `scripts/update-feed.sh`, then `CRAB_UPDATE_CHECK_SMOKE=1` on a bundle built with `CRAB_UPDATE_FEED_URL=…`; `swift test --filter "BrowserUpdateInstallTests|UpdateStatusTests"` | `UPDATE-CHECK status=…` names the feed's version (or says required when below its floor); a newer version downloads, verifies and installs; a tampered digest or ad-hoc signature is refused with a visible message and the old app stays installed |
| Boundary | `swift test --filter PolicyEngine`, plus a live no-token request to the tier-2 listener and a file-navigation attempt | Defaults off; token required; denials are explicit; no cross-profile read |
| Socket reclaim | Attach `crab repl`, run `crab doctor` and `crab exec capabilities`; reclaim with `crab doctor --reclaim`; with two clients try `--reclaim` (must refuse) and `--all` | Doctor lists clients without taking a slot; the second exec succeeds alongside the first; reclaim of one frees it; with several, a bare `--reclaim` names the clients and refuses, `--all` frees them; a non-`crab` pid is untouched |
| Read-only observer | `CRAB_BUNDLE=dist/CrabScape.app ./scripts/read-only-smoke.sh` | Prints `READ-ONLY OBSERVER PASSED`: the read socket is published at mode `0600`, a reader lists tabs with no writer and while a writer repl holds the slot, `open_tab` on the reader is denied for `act:tabs(own)`, `status` names both, a reader alone is healthy (`doctor` 0), and the read socket still works after the writer is killed |
| Field verbs | VAN-shaped fixture with a hidden 15 KB textarea and an AngularJS-style listener; inspect the audit file | `set_field` round-trips byte-identically; listeners fire once; `verified` is honest; audit has selector + SHA-256, not the value |
| Rows, selects, coordinates | `CRAB_BUNDLE=dist/CrabScape.app ./scripts/field-notes-9-10-smoke.sh` | Three plain-text rows are addressable by scope with tag/id/name; the interactive read is unchanged; a passage handle clicks the row the page saw; an invalid scope is refused as invalid CSS; an unmatched select value is refused with the selection intact; a matching value verifies; the viewport capture's CSS area matches the image and a converted screenshot point clicks the intended row at 1.2× zoom; a full-page capture reports the document's CSS size, clamp and image bound |
| Downloads (ordinary path) | `CRAB_BUNDLE=dist/CrabScape-Download.app ./scripts/download-smoke.sh` (debug bundle; see the script header) | A person-profile `Content-Disposition` attachment and a blob `download="photo.jpg"` both land under their chosen names, complete, with no Chromium temp dotfile sibling |
| Native surfaces | `CRAB_BUNDLE=dist/CrabScape.app ./scripts/native-surfaces-smoke.sh` | A page-triggered file chooser and an HTTP auth challenge appear in `get_surfaces` as blocking person-owned rows, refuse page work with their own ID, and `cancel_surface` unblocks the page without choosing a file or supplying a credential |
| Frames | Fixture with same-origin and cross-origin iframes; `list_frames`, frame read, frame handle click | Correct parentage; frame text differs from top; stale id is `noSuchFrame`; OOPIF support matches the measured S10 result |
| Full page | 3× viewport page and a 30 000 px page; read `window.innerHeight` after each capture | Taller image for `full_page: true`; default unchanged; clamp reported; override cleared on success and timeout |
| CDP honesty | CDP on with no MCP, with an MCP session, with a DevTools client, and with detection unavailable | Four correct UI states; `capabilities.unmediated_devtools.audited` is false; no state claims "none attached" when detection is unavailable |
| Logs | Force an engine failure, a policy denial, and a workspace corruption | Each is diagnosable from the log/export without page content |
| Purchase | Fresh install, no license | Paid surface closed; purchase/restore works; offline relaunch keeps the license |

---

## 6. Risks

| Risk | Mitigation |
|---|---|
| CEF plus App Sandbox blocks distribution | Decide DEC-1 early; validate the sandbox path on a clean Mac before building monetization around it |
| A license server becomes a single point of failure | Prefer signed offline licenses; make validation fail closed but explain the recovery path |
| Telemetry contradicts the product's trust story | Opt-in only, content-free schema, local buffer, visible kill switch, published schema |
| Multi-window breaks the single-controller assumptions in `BrowserController` | Model the controller-per-window change before E1; add window-count regression tests first |
| CEF omits a cross-origin OOPIF from the frame tree, so the Beefree-style canvas stays CDP-only | S10 is a stop-condition spike: measure on the pinned CEF, document the limit, and do not advertise OOPIF reads until it passes |
| A framework ignores the dispatched `input`/`change`, so `set_field` does not replace a scope write | The fixture measures it; `verified: false` is the honest result; CDP remains the documented fallback for that page |
| `get_field`/`set_field` become a credential path | Refuse password and file inputs, cap the value, keep the script fixed and non-extensible, and require security-review sign-off in S14 |
| A full-page capture fights a responsive page or leaks a metrics override | Restore in `defer`, serialize captures per tab, clamp and report `is_truncated`, and test the restored viewport after success and timeout |
| The status file goes stale and doctor reports a holder who is gone | Cross-check host pid, `startedAt`, and socket inode; make stale a distinct exit code; never treat a missing file as "no client" |
| `crab doctor --reclaim` kills a process that is not the holder | Restrict to a confirmed `crab`/`crab-mcp` pid, require confirmation or `--yes`, never signal the browser, and test the refusal path |
| The disabled command set grows faster than it shrinks | Enforce the WS-E rule: every unimplemented ID has an owner and milestone or is removed |
| Release automation is exercised for the first time under deadline | Run A1 on a throwaway version before the first real release; keep the notarization result and installer logs |
| Update install introduces a code-execution path | Verify Developer ID signature and version monotonicity before replacement; refuse downgrades and unsigned payloads |

---

## 7. Non-goals

- Do not bundle a model or add a first-party AI backend. The product's position is that the agent is the one the person already uses (`Package.swift` and the agent surface depend on this).
- Do not enable CDP or tier-2 HTTP by default. Both stay fail-closed opt-ins.
- Do not put page content, URLs, titles, or search queries into logs, telemetry, or audit records.
- Do not gate browsing or the authorization boundary behind a license.
- Do not add a second mutation path for agent actions; the controller remains the only writer.

---

## 8. Immediate next actions (this week)

1. Write DEC-1–DEC-5 and C1; assign an owner to each.
2. Run A1 with real credentials and record every failure; this is the longest-lead item and it validates the distribution runtime policy.
3. Land B1 (CI running `scripts/check.sh`) so the rest of the work cannot regress silently.
4. Land B3's logging facade and the first five categories before adding monetization, so purchase and update failures are diagnosable.
5. Before the next external agent session, land WS-G's S1–S5: a published holder, a refusal that names it, a repl lease, an explicit reclaim, and `crab doctor`. The session-5 socket blocker cost more than every page gap combined.
6. Cut the E1 design note (controller-per-window) before touching `cmd.newWindow`. Done 2026-10-29: [`.plan/e1-controller-per-window.md`](.plan/e1-controller-per-window.md) designs one shared workspace with one controller per window and is blocked on DEC-5.

---

## 9. Evidence base

This plan is derived from the code and runtime audit of 2026-10-28: `Package.swift`; 308 Swift files under `Sources` and `Tests`; `scripts/check.sh`, `scripts/release.sh`, `scripts/test-count.sh`, and the entitlement files; `swift build`; `swift test` (735 XCTest + 798 swift-testing, 0 failures); `spctl` on `dist/CrabScape.app`; and a launch of the bundle with a scratch support directory driven through `crab open_tab`, `wait_for_navigation`, and `get_page_text`. Markdown documents were not used as evidence for the gap findings; they are referenced only where this plan needs to point at an existing contract.


## UI/UX continuation — 2026-10-31

Agent workspace hill-climb completed: replies before administration, compact composer and speaker
labels, bounded task history, and one stateful tab-access card with Take over. Direct blind comparison
of eight states at three sizes: 39.17 → 75.33/100, no viewport regression. Two run-state regressions
were fixed (live dismissal allowing another run; arbitrary shared-tab targeting). Native QA exposed
and fixed excerpt-only chat routing via `select_page_session(turn_id)`, preserving browser authority.
All 1,730 tests and the real CEF cooperation/draft-relaunch check pass. Evidence, rejected capture
incidents, limitations and next headroom: [workspace recovery ledger](hillclimb/workspace-recovery-ledger.md).


## UI simplification and field notes 7 — 2026-10-31

The next guarded hillclimb removes repeated info text, duplicate next-action helpers and connection
furniture. Direct blind comparison:61.42→73.42 (+12.00), every viewport improves. The quieter trace
experiment was reverted because optional diagnostics lacked a visible retrieval affordance.
[Guarded ledger](hillclimb/workspace-guarded-ledger.md).

[Session-7 reconciliation](.plan/field-notes-7.md) separates already-built status/observer features
from the remaining explicit page-reveal problem. The MCP startup-refusal gap is fixed using the
existing holder diagnostic with stale/self protection and three real-process regressions. External
relay ownership and multi-writer arbitration remain separate from this UI/diagnostic change.

## Field notes 8 — coordination reliability — 2026-10-31

The [session-8 reconciliation](.plan/field-notes-8.md) records the successful 178-contact Crab-only
batch and all nine findings. This pass fixes dead-browser status, idle repl disconnects, bounded CLI
waits, inspectable tab authority, missing writer attribution for field/coordinate input, and explicit
element-only verification. Observer writes now fail before they can acquire tab ownership. Native
select cancellation, selector-rich/scoped handles, named graceful reclaim, and external FIFO relay
supervision remain open with concrete acceptance fixtures. No additional UI helpers are introduced.

## Native page controls — 2026-10-31

Native JavaScript dialogs now have asynchronous tab-bound sheets and explicit read/respond actions,
with one-shot identity, reset handling and the same tab authority as other page input. Semantic
`select_option` chooses by label/value without opening the native menu. Element metadata identifies
native pickers so pointer/key calls can direct the client to selection, platform field writes or
person file selection. Custom ARIA widgets retain normal input. A field event that opens a dialog
releases its tool with an interrupted-action error rather than parking the writer. Acceptance,
remaining native classes and final evidence: [native controls](.plan/native-controls.md).

## Field notes 9 and 10 — row addressing, select honesty, coordinates, and tab handles — 2026-11-01

The [session-9/10 reconciliation](.plan/field-notes-9-10.md) turns five field findings into three
surface changes, one pinned rule and one partly-explained result, without adding helper rows:

- **A plain-text row is addressable.** `get_element_handles` takes an optional `selector`; every
  visible match becomes addressable, including a `<strong>` row that carries no interactive role.
  Elements report `tag`/`id`/`name` for identity, and an invalid selector is its own refusal rather
  than an empty page. This is the batch form of `get_dom_outline` → `wait_for_selector`, and it
  closes N7/N8's "repeated row with no handle".
- **`set_field` cannot silently empty a `<select>`.** A value no option holds is refused before the
  control is touched, with no events dispatched and the previous selection intact; the repair named
  is `select_option` with the visible label. This is the VAN failure in `FIELD-NOTES-9.md` §2.
- **A screenshot can be aimed at.** `screenshot` reports `css_width`/`css_height`, the captured area
  in CSS pixels. For the viewport capture that covers the image, and a content point converts with
  `css_width / width` (the content starts at the image's origin; a scrollbar gutter only occupies its
  last pixels), so a pixel read off the image converts instead of landing on the pane's right rail
  (`FIELD-NOTES-10.md` §2). For a full-page capture the height is the document's, and y is **not** a
  `click_at` point.
- **A live `tb_…` handle is pinned as canonicalised.** A live engine handle is resolved to the durable
  `si_…` once at the tool entry, before policy and the seams; the inline rule is now a named helper
  with a positive and a negative (foreign-profile) regression, and a stale handle still fails under
  its own name (`FIELD-NOTES-9.md` §4). The note's separate `si_…` identity loss after a rearrange
  remains open.
- **An empty `list_downloads` is partly explained.** The store is profile-scoped, so a download
  started in a person's shared tab is recorded under that person's profile and is invisible to the
  session; an agent-controlled tab is denied outright. That explains an empty list, not the
  Chromium-style temp filename also reported in the Drive session — that remains open with a named
  next fixture, and no rename heuristic is added over a file the engine may still be finalising.

Acceptance: `scripts/field-notes-9-10-smoke.sh` against a scratch bundle (three plain-text rows with
identity, a passage-handle click, invalid-scope refusal, unmatched/matched select writes, the
`css_width` ↔ outline/native check at 1.2× zoom, and a full-page document-size check). It joins
`scripts/local-smoke.sh`. Tests and the open
dotfile fixture: [.plan/field-notes-9-10.md](.plan/field-notes-9-10.md).

## Multiple agents at once — 2026-11-01

The single stdio writer slot is gone. The writer socket serves up to **four** concurrent clients
(matching the tier-2 HTTP cap), each a distinct `as_…` session with its own grant, approvals, event
subscription, page sessions and work items. The read-only socket serves up to four observers. The
safety model did not change: a tab opened by one session is `owned_by_other_session` to another
(readable through the model, refused for actions), a person-shared tab belongs to the session it was
shared with, and the controller's per-tab single-writer rule is still the only thing that decides who
may act. There is no global mutation queue and no interleaving of two agents on one page.

- `agent-status.json` now carries `stdio_clients` and `read_only_clients` arrays plus per-socket
  capacities; the singular `stdio_client`/`read_only_client` keys remain as a v1 projection of the
  first client. `crab status` prints `clients: N/4` and names each; `crab doctor` is **healthy with
  clients below capacity** and `contended` (exit 2) only when the socket is unavailable or at capacity.
- A capacity refusal names every client and the repair, instead of a generic "another client" close.
- `crab doctor --reclaim` still works for one attached client; with several it requires `--all` or
  `--pid <pid>` so a person cannot signal every agent by accident. Targets remain kernel-confirmed
  `crab`/`crab-mcp` processes, never the browser and never an unconfirmed pid.
- Acceptance: `scripts/doctor-smoke.sh` attaches a repl and proves a second `crab exec` succeeds
  alongside it, then reclaims; `scripts/install-page-smoke.sh` does the same in the install walk;
  `AgentStatusTests` proves two live clients in the status record, one leaving without evicting the
  other, and a real `crab-mcp` refused at capacity by name.

The multi-client change supersedes WS-G S2's single-client refusal; the status/reclaim machinery from
S1–S5 remains the observability layer.

## Field-notes follow-up — 2026-11-01

Four gaps from the session-9/10 list, plus the ordinary download path:

- **Stale bundle is visible.** `agent-status.json` publishes a `build` block (version, build number,
  tool count and a SHA-256 of the sorted tool names). `crab status` prints it; `crab doctor` and
  `crab status` warn when the app's digest differs from the catalogue the CLI was built from, and a
  record with no `build` says it predates the check. That turns FN9 §1 from a manual mtime ritual
  into a visible fact.
- **A wedged tab is honest.** A page read that times out records `lastPageReadTimedOutAt`;
  `get_tab.live` reports `unresponsive: true` and `last_page_read_timed_out_at` even when
  `is_loading: false, progress: 1`. A later successful read clears it.
- **Identity survives a pane rearrange.** `AgentPageActionTests` pins `set_pane_width` against every
  durable `si_…` id; the field note's lost id was a stale client, not a model re-mint.
- **`press_key` takes modifiers and single-character keys.** `⌘E` is `key: "e"`, `modifiers: "cmd"`;
  named keys accept modifiers too. An Option combination macOS treats as a dead key can reach the page
  as `key: "Dead"`, with the modifiers still delivered; the live smoke checks Cmd+E end to end.
  Unknown modifiers are refused, and a backend that cannot send them throws `unsupported` rather than
  sending the unmodified key.
- **The ordinary download path is measured.** `scripts/download-smoke.sh` (debug bundle) proves a
  `Content-Disposition` attachment and a blob `download="photo.jpg"` both land under their chosen
  names with no Chromium temp sibling. The Drive `.com.chesterhillsolutions.crabscape.*` file is
  therefore not the destination policy or a plain blob download; the open hypothesis is an
  interrupted/finalising download (slow download + quit fixture). No rename heuristic is added
  without that repro.

Acceptance: `./scripts/check.sh` (1,796 tests), `scripts/download-smoke.sh` against
`dist/CrabScape-Download.app`, and the existing live smokes.

## Native interaction surfaces — 2026-11-02

The browser used to handle one native surface generically (JavaScript dialogs) and left the rest
implicit: a file chooser had no engine handler, and an HTTP auth challenge was cancelled by the kit's
default before the app saw it. A tab could therefore be visibly waiting while the agent only saw a
timeout.

The surface contract is now one model (`EngineNativeSurface`) with an owner and a blocking flag, read
by `get_surfaces`:

- **Agent-owned**: `alert`, `confirm`, `prompt`, `before_unload` — answered with `handle_dialog`.
- **Person-owned, blocking**: `file_chooser` (a real `NSOpenPanel`/`NSSavePanel` sheet, via a new
  `on_file_dialog` bridge in the pinned CefSwift) and `http_auth` (an `NSAlert` credential sheet).
  The agent may `cancel_surface`, never answer; paths and credentials never enter the agent wire,
  audit log or status file.
- **Person-owned, non-blocking**: `permission` — the existing cooperation notice, now named in the
  same list so a site that is not working has an explanation.

Any blocking surface refuses page work with `NativeControlError.surfacePending` naming its ID and
kind. Closing a tab cancels a pending chooser/challenge, and CEF reset/navigation invalidates the
callback rather than answering a new page. `scripts/native-surfaces-smoke.sh` proves a
page-triggered chooser and a Basic-auth challenge are visible, blocking and cancellable over the real
socket without choosing a file or supplying a credential.

Acceptance: `./scripts/check.sh`, `scripts/native-surfaces-smoke.sh` and the existing native-controls
fixture.

## Ardia adoption — prioritized, 2026-11-11

**Status: researched and queued; no implementation or benchmark comparison claimed.** Evidence: [pinned upstream research and source comparison](.plan/ardia-benchmark-research.md). These priorities apply within this follow-up, without displacing release/security P0 work or the [basic-browser validation gate](.plan/basic-browser-validation.md). ARD-03 supports that gate's REL-04 and may run during validation. The other implementation slices follow the gate; their research and planning are complete enough to schedule now. Owner: coding agent; each slice has its own verification and does not authorize unrelated features.

Ardia's immediately useful contribution is its local task environments and measurement discipline. Crab already has `run` with projection, bounded default action diffs, paged table/text reads, fresh-target actionability, session-owned tabs and stop/revocation controls. Extend those seams rather than adding another runner or another scripting surface. The source comparison also found concrete gaps in our eval checks, so trustworthy measurement precedes importing a larger corpus.

| Order / ID | Priority / size | Work and reason | Acceptance / dependency |
|---|---|---|---|
| 1 / **ARD-01a** | P1 / S | **Make deterministic eval checks fail on missing or contrary evidence.** `expect.within` currently always succeeds; missing person-state evidence defaults to unchanged; `denied_with` accepts unrelated failures; an empty audit is not flagged. The current selftest can pass despite these defects. Extend `evals/crab_eval/{case,gates}.py` and expectation selftests, not product policy. | Known-bad fixtures independently falsify **every** expectation, including wrong denial code, absent state/audit evidence, over-budget work and malformed data. Missing mandatory evidence is unmeasured/error, never a pass. Expected policy denials remain distinguishable from transport errors. Existing local cases still have an explicit outcome. |
| 2 / **ARD-01b** | P1 / M | **Make records and model execution support a defensible comparison.** `record.metrics` mutates `run` steps and counts characters as bytes; its `wall_seconds` is summed tool time. The model driver omits usage and full call evidence and advertises an unimplemented provider path. Fix recording before collecting scores. | After ARD-01a: repeat metric calculation is identical and leaves the trajectory intact; UTF-8 bytes and nested batch actions are correct; preserve arguments/replies/errors/call IDs/timings locally. Report end-to-end elapsed and tool time separately, provider/model/effort/tool+fixture revisions, input/cache/output tokens and cost when available (unknown stays null). Unsupported provider/config fails before app/model launch. Timeout/max-turn/reset/checker failure cannot become success. Preview limits simultaneous clients rather than total serial cells. Tests use mocked model replies; no paid run required to complete this slice. |
| 3 / **ARD-02** | P1 / M | **Adapt pinned Ardia task servers to the existing eval harness.** Start with calendar, versioned-doc research and cross-origin scheduling: deterministic writes, wrong-version traps and coordination across origins, without a new engine or drag primitive. This is the local-first portion of S37, ahead of its large external suites. | After ARD-01a/b: one command previews and runs a task with a fresh scratch browser/profile, runner-owned server/reset/check lifecycle, deadlines and unconditional teardown. Pin commit + fixture hashes, retain source notices, keep checker/source outside agent context, and expose only the bounded MCP tools to the model. Independently verify server state, unchanged unrelated records and unchanged reset timestamp; partial credit is separate. Missing/dead checker is exit 2/unmeasured; measured failures/timeouts are exit 1; only evidenced completion passes. Validate fixture selftests/traps and a scripted control before opt-in model trials (three repeats, one serial lane). Publish failures and unknowns as well as successes. Never add live/model runs to `check.sh`. |
| During REL-04 / **ARD-03a** | P1 / M | **Establish a paired Swift/Rune browser-performance baseline.** Transfer Ardia's interleaved runs, local fixtures and full-process accounting to the already-required REL-04 measurement. Separate UI/framework cost from CEF work before optimizing either. | Reuse validation build identities/fixtures; same CEF revision and configuration for a UI-only comparison. If engines differ, label the comparison as combined changes. Measure cold/warm launch to window **and usable page**, tab-switch paint, input/scroll/resize latency, idle CPU/wakeups and app+helper physical memory at 1/10/20 tabs and after close. Record signing, viewport, foreground/occlusion, app sleep, pump mode, machine activity, samples and exclusions. Interleave builds, collect at least six launches and two sessions each, report ranges/sample counts; repeat ambiguous regressions. Keep CEF's 30 Hz fallback separate. No benchmark-driven threshold until a baseline exists. |
| After ARD-03a / **ARD-03b** | P2 / S | **Ratchet stable work counts.** Adopt the principle behind Ardia's count ceilings, using Crab/Rune counters rather than React-specific instrumentation. | After gate: measure redraws, wake/pump calls, state writes and MCP calls/bytes where available; establish repeatability before choosing ceilings. Separate exact/noisy/unmeasurable counters, version counter definitions, require a reason to raise a ceiling and automatically expose newly unmeasured work. No default busy loop or new production telemetry service. Timing remains a reported measurement where too noisy to gate. |
| 4 / **ARD-04** | P1 / S | **Ship concise agent recipes using our existing verbs.** Extend WS-N's onboarding skill work; Ardia's short task-first instructions teach cheap reads, batching and verification more effectively than a catalogue alone. Include multi-page collection as a bounded recipe, not another orchestration tool. | After gate; reuse `AgentMCPConfiguration`, CLI help and existing setup UI. Recipes cover connect/status, choose a read, page until complete, `run` + `keep`/`summary_only`, inspect default change/outcome, wait, re-read after stale handle and stop/handoff. State privacy/provenance/element-vs-server verification limits; use owned tabs and close only those opened by the recipe. Examples run against fixtures; measure calls/bytes before and after on ARD-02 tasks. An optional installer names exact destinations, handles versions and refuses foreign files; no automatic global config edits or permission bypass. |
| 5 / **ARD-05** | P2 / S | **Add selector-scoped rendered text as a narrow retrieval extension.** Existing `get_page_text` is paged but lacks a selector; outline/table/grep cover other shapes. Reduce repeated whole-page reads only where scoped content is needed. | After gate + ARD-02 baseline. Extend the existing read family and EngineBridge; preserve UTF-8 paging, mutation token, frame routing, provenance and truncation. Bind continuation to selector/read options as well as document/mutation identity. Define zero/multiple-match behavior and DOM order. A long-page fixture proves selected content is complete, irrelevant content excluded and output/call cost reduced. No new generic JS entry point. |
| 6 / **ARD-06** | P2 / M | **Collect virtualized/scroll-loaded rows with bounded, truthful progress.** `read_table` pages mounted DOM; it cannot promise rows a virtualizer has not mounted. Reuse it with bounded scrolling before considering a new tool. | After gate + ARD-02 + a grid failure demonstrating the gap. Capture a scripted `read_table`/scroll/re-read control first. If an atomic helper is needed, give it a named container and strict row/scroll/time budgets, check acting authority on every scroll, preserve cancellation, deduplicate by stable row identity, detect no-progress/end/mutation and return observed rows with `complete`/stop reason. Restore the original scroll position only while authority still holds and report restoration failure. Never return recycled row handles as durable record identities. Recycled nodes, repeated labels, nested scrollers and endless loading must not produce false completeness or silent duplicates. No automatic stale-handle retargeting; no hidden-API access. |
| 7 / **ARD-07** | P2 / S | **Expose control-state-only changes through existing reads/diffs.** Crab already reports default bounded action diffs; the focused gap is checked/selected/expanded/disabled state changing without text/element membership changing. | After gate + measured task need. Extend existing element/fingerprint/change types, retain current budgets and `diff:none`, and keep field/provenance boundaries. A fixture with constant labels proves checkbox, option, expansion and disabled changes are observed without claiming a server save. Password/file values stay excluded; rerendered replacement nodes stay stale. |

**Execution order:** continue basic-browser validation, incorporating ARD-03a for REL-04. Once that gate is complete, ARD-01a → ARD-01b → ARD-02 → ARD-04, then ARD-05/06/07 only as their fixtures justify; ARD-03b follows a repeatable baseline. These are pending slices, not additions to the completed-feature ledger. S31's bounded drag/hover is reused for later expenses/kanban tasks; keyboard alternatives are reported separately and do not validate drag.

**Defer / do not import:** Ardia's pre-November-9 scores as baselines; arbitrary JS/eval or shell/API shortcuts in the bounded-MCP lane; automatic replay of stale refs; shared site notes injected as trusted instructions; its parallel scheduler before serial results are trustworthy; React Native/Expo UI or shader reconstruction. A Chrome-framework backend remains a **P3 conditional investigation**, triggered by a documented CEF capability blocker plus an explicit engine decision. It must estimate Chromium patch/rebase/security/build ownership, license notices and all EngineBridge contracts, and prove a disposable host before any migration. Ardia's task scores do not establish a reason to switch engines.

**Research verification:** existing `evals/run.py selftest` and default `preview` passed. Small offline probes nevertheless reproduced each ARD-01a false-positive path, mutable batch metrics and character-vs-byte counting; these are narrow source/runtime findings, not a claim that all existing eval runs are invalid. No app/model benchmark, product change, new dependency or machine-setting change was performed by this planning update.

## Kitesurf adoption — queued, 2026-11-14

**Status: researched and queued; no implementation, dependency, account or benchmark comparison claimed.** Evidence, rejected candidates and full acceptance: [`.plan/kitesurf.md`](.plan/kitesurf.md). Kitesurf is Cloudflare's open-source (Apache 2.0) browser engine on Workers — Blitz/Stylo/Boa/Vello, a CDP subset, no Chromium, one isolate per page, 3–7× less CPU and memory than warm Chromium at ~1.8× the wall time. It has **no persistent authenticated session, no bot-challenge handling, no video or WebGL**, and its docs route those cases back to Chromium. **It is not a candidate engine for this product.** Two things survive the assessment; the rest is recorded as rejected so it is not re-litigated.

| Order / ID | Priority / size | Work and reason | Acceptance / dependency |
|---|---|---|---|
| During gate / **KIT-01** | P1 / S | **Agent-observable parity harness.** The 75-case gate measures a person's experience; nothing measures what the *client* sees between the Swift baseline and the Rune candidate. Kitesurf's contribution is the pattern: same steps, two engines, compare assertions and rendered output at every step. `LD-1` permits it as `REL-04` measurement support, exactly as `ARD-03a` is. | New `evals/parity.py` + `evals/crab_eval/compare.py`, one scripted recipe, no `Sources/` change. Field-level diff `{tool, path, baseline, candidate}`; ids/nonces/timings normalised out; a missing run is `unmeasured` (exit 2), never parity; screenshots compared by dimensions and perceptual hash and labelled "our two builds", not Chromium fidelity; **the comparator must be seen to fail** on an altered result; timings reported, never gated before a baseline; stays out of `check.sh`. |
| Release gate / **KIT-02** | P1 / S | **Agent-authority destination guard.** A prompt-injected agent can point an owned tab at the router, a NAS or a metadata endpoint and read it with `get_page_text`; content is the exfiltration risk, not the packet. Scheme refusal exists and `FilterList` deliberately exempts loopback for the person, so nothing classifies *where* an agent-navigated tab points. Cloudflare gets this for free from disposable isolates; we get it from one destination decision applied to every path an agent can reach. | New `PrivateNetworkDestination` classifier (IPv4/IPv6 ranges, `localhost`/`*.localhost`, single-label hosts, `.local`/`.internal`/`.home.arpa`/`.lan`, and encoded forms incl. `0x7f000001`, `2130706433`, `127.1`, trailing dot; userinfo must not misfire). New capability `navigate:private-network`, absent from `readOnly`, in `verbsNeedingConfirmation`. Enforced at the tool boundary, at `decideNavigation` for `.agentOwned`/`.lent(…, .agent, …)` tabs (covers redirects and `window.open`), and after settle. Fixture counter proves zero requests served for a refused hop; person tabs and `FilterList` untouched. Residuals recorded, not claimed away: a public name resolving privately, DNS rebinding, and subresources with no `get_resource_request_handler`. |

**Execution order:** KIT-01 during the gate as measurement support; KIT-02 alongside WS-F before any release that documents the agent boundary. These are pending slices, not additions to the completed-feature ledger.

**Rejected, not deferred:** Kitesurf as a local or remote backend (no authenticated session, no bot-challenge, no video/WebGL, beta, and it contradicts the local-agents and tier-3-deferred locked decisions); porting its code across the seam; CDP or `chrome-devtools-mcp` as the surface (135k tokens on a navigate where every tool here is budgeted); a second local engine; a screenshot/scene sidecar (`get_element_handles`, `element_at_point` and `mutation_gen` already answer it); scene streaming into agent context; WPT-style conformance work (that tests Chromium, not our parity); WebMCP (real, experimental, and new feature work behind the gate — watch, do not queue); a fault-injection pass over the tools (owned already by `cef-shutdown-latency`, `quit-reliability` and `reliability-remediation`); loop-metric definitions (a paragraph in `ARD-01b`, not a ticket). Revisit only on a written trigger: measured parallel public-page need, an explicit decision to fetch remotely, or a documented CEF isolation blocker.

**Adjacent finding, routed not fixed:** `PolicyEngine.supportsNavigation` permits `data:` without `executeScript`, so `data:text/html,<script>…` is reachable in an agent-owned tab. That belongs in `SECURITY-REVIEW.md` as its own question.

**Decisions open:** D-KIT-1 — one `navigate:private-network` capability, or a per-origin dev-server allowlist? D-KIT-2 — does the post-settle close belong in KIT-02, or wait for a failure that needs it?
