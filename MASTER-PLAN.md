# Master plan — closing the evaluation gaps

Status: in progress, 2026-10-29. Landed since the audit: B1 (CI), B3 (diagnostic logging), B6 (executed test-count gate), E2 (Print), E3 (Save Page as PDF), E4 (full screen re-enabled), E5 (first-run explanation), E6 (archive list).
Basis: code audit + runtime smoke of the 2026-10-28 tree (308 Swift files, 40,798 lines; `swift build`; 1,533 executed tests; `dist/CrabScape.app` 1.0 launched against a scratch support directory and driven through the bundled `crab` CLI).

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
| Product | 18 of 87 commands disabled, including New Window; single-window app; library/import/profile surfaces absent | P1/P2 |

### 1.1 Gap register

| ID | Gap | Current evidence | Blocking? |
|---|---|---|---|
| G1 | No shippable artifact | `spctl -a -vv dist/CrabScape.app` → `rejected`; signature origin is Apple Development, not Developer ID; `scripts/release.sh` supports signing + notarization but no notarized package exists in `dist/` | Yes |
| G2 | Update channel unconfigured and non-installing | `Check for Updates` reads `CrabUpdateFeedURL` from Info.plist (`Sources/Features/BrowserUpdates.swift:14`); no feed is set, so `BrowserUpdateChecker.check` throws `.notConfigured` (`Sources/BaseKit/BrowserUpdate.swift:88`); the only update action opens a download URL in the system browser | Yes |
| G3 | No CI | No `.github/` or equivalent; gates exist only in `scripts/check.sh` and run when a person remembers | Yes |
| G4 | No runtime observability | Zero `os_log`/`Logger` call sites in `Sources`; no crash reporter; failures surface only in UI state or stderr | Yes |
| G5 | No monetization | No StoreKit, Stripe, license-key, trial, or entitlement path anywhere in `Sources`; Settings has no account or purchase section (`Sources/Features/SettingsView.swift:35-47`) | Decision, then P1 |
| G6 | No usage or retention signal | No analytics/telemetry code; no activation, session, or return-use events | P1 |
| G7 | Command surface incomplete | 18 of 87 catalogued commands are in `CommandCatalog.unimplemented` (`Sources/BaseKit/CommandCatalog.swift:49`), including `cmd.newWindow`, `cmd.importFromBrowser`, and `cmd.openLibrary`. Print, Save Page as PDF, Toggle Full Screen, View Archive, and Clear Archive left the set with E2–E6. | P1 for New Window; P2 for the rest |
| G8 | Single window only | `cmd.newWindow` and `cmd.newLittleWindow` are unimplemented. Full screen is implemented again and targets the controller's own window rather than `NSApp.keyWindow`; the multi-window ownership decision remains DEC-5. | P1 |
| G9 | No archive or library surface | The sidebar footer restores only the last closed tab; `cmd.viewArchive`, `cmd.openLibrary`, `cmd.clearArchive` are unimplemented | P2 |
| G10 | Release runtime policy unverified | App entitlements are deliberately empty and sandbox is off; distribution policy is selected by `CrabDistribution` in `Sources/CrabApp/CrabMain.swift:233`, which only `scripts/release.sh` sets. No package has exercised that path | P0 (with G1) |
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
| DEC-5 | Multi-window semantics | One controller per window over one shared workspace vs one workspace per window | `Workspace` already models multiple windows (`Sources/BaseKit/Workspace.swift:26`); the gap is ownership and command routing, not schema. |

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

Anything in the table without a named person is still unowned. With E6 landed, the next unblocked code items are E7 (import) and E8 (profiles); E1 remains gated on DEC-5, and A1 remains gated on the certificate and notary profile.

---

## 3. Workstreams and ordered backlog

### WS-A — Release and distribution (P0)

**Outcome:** a stranger on a clean Mac can install a notarized build and receive updates.

| ID | Task | Acceptance | Depends |
|---|---|---|---|
| A1 | Exercise `scripts/release.sh --notarize` with a real Developer ID identity and notary profile | `dist/CrabScape-<version>.zip` exists; `spctl -a -vv` says `accepted`; `stapler validate` passes | DEC-1, G10 |
| A2 | Verify the distribution runtime policy (`CrabDistribution`, sandbox/keychain choice, CEF helper entitlements) on a clean user account or clean Mac | App launches, renders a page, opens the agent socket, and quits cleanly; no keychain or sandbox denial in Console | A1 |
| A3 | Publish an HTTPS update feed and a release manifest | `Check for Updates` reports "up to date" against the feed instead of `.notConfigured`; a newer manifest is detected | A1, DEC-4 |
| A4 | Implement update download + verification + install (or explicitly scope to "open download page") | Update downloads over HTTPS, verifies the Developer ID signature, replaces the app, relaunches; a tampered download is refused with a visible error | A3, DEC-4 |
| A5 | Publish install and first-run instructions for a stranger | A person who has never seen the repo can install, launch, and connect one agent app using only the published page | A1, A2 |
| A6 | Add a rollback path | A bad release can be superseded by a higher version; the feed documents the minimum supported version | A3 |

**Out of scope:** App Store packaging unless DEC-1 selects it; auto-update without user action.

### WS-B — Operability baseline (P0)

**Outcome:** regressions are caught before release, and failures are diagnosable after release.

| ID | Task | Acceptance | Depends |
|---|---|---|---|
| B1 | Add CI that runs `scripts/check.sh` on every push and pull request | A failing test, seam violation, or ambush fixture fails the pipeline; green run is required to merge | None |
| B2 | Add the release pipeline to CI (manual dispatch, signed artifacts) | CI can produce the same notarized artifact as A1 from a tagged commit | A1 |
| B3 | Add structured logging behind one facade (`Logger`/`os_log` categories), no page text or URLs by default | Logs cover launch, engine lifecycle, agent session lifecycle, policy denials, workspace save/recovery, and update flow; a test asserts page-derived fields are absent | None |
| B4 | Add opt-in crash reporting with symbolication | A forced crash produces a report containing app version, build, OS, and stack trace; no page content | DEC-3 |
| B5 | Add a diagnostics export for support | One action writes a redacted archive: versions, settings (secrets removed), recent log lines, agent session summary | B3 |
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
| E1 | Implement `cmd.newWindow` with the window ownership model chosen in DEC-5 | Two windows open, each with its own active space and pane selection; both persist and restore; the agent surface lists both; closing one leaves the other running | DEC-5, G8 |
| E2 | Implement Print via CEF's print path | Print opens the system panel; cancel leaves the page unchanged; a test covers the command's enabled state | None |
| E3 | Implement Save Page As | Save writes the page (format chosen by the command) to the chosen location; failure produces a visible error, not a silent no-op | None |
| E4 | Fix the full-screen window-count bug and re-enable `cmd.toggleFullScreen` | Done: entering and leaving full screen keeps one window and one controller; `FullScreenSmoke` reports `1/1/1` with the same window visible; `FullScreenGuard` is deleted | G8 |
| E5 | Make first-run state explicit | Done: a blank workspace with no history shows an inline card naming Personal and Agent; `Set up an agent` opens the section's setup; dismissal persists in settings. | G12 |

**Landed 2026-10-28/29:** E2 (`Print…`, ⌘P), E3 (`Save Page as PDF…`, ⌘S), E4 (`Toggle Full Screen`, ⌃⌘F), E5 (first-run explanation), and E6 (archive list). Print and PDF are recorded against the fake tab; full screen is bound to the controller's `hostWindow` instead of `NSApp.keyWindow`, and the live `FullScreenSmoke` reports `before/during/after = 1/1/1` with the same window visible. The first-run card is state-driven and its dismissal is persisted in `settings.hasSeenWelcome`; the archive overlay lists, searches, restores, and clears closed tabs, with clear behind a confirmation.

#### P2 — after the first release

| ID | Task | Acceptance |
|---|---|---|
| E6 | Archive and library view (`cmd.viewArchive`, `cmd.openLibrary`, `cmd.clearArchive`) | Archive done: archived tabs are listable, searchable, restorable, and clearable. `cmd.openLibrary` stays disabled until the Library has Easels/Notes content to show. |
| E7 | Import from another browser (`cmd.importFromBrowser`) | Bookmarks/history import from at least one source, with a dry-run summary and no silent overwrite |
| E8 | Profiles (`cmd.newProfile`, `cmd.changeProfile`) | Profile creation and switching exist, with per-profile storage and clear separation |
| E9 | Folders and space management (`cmd.newFolder`, `cmd.manageSpaces`, `cmd.renameSpace`, `cmd.collapseAllFolders`, `cmd.expandAllFolders`) | Sidebar organisation is editable and persists |
| E10 | Library extras (`cmd.newBoost`, `cmd.boostGallery`, `cmd.viewBoosts`, `cmd.newNote`, `cmd.newEasel`, `cmd.editSpaceTheme`) | Either built or removed from the catalogue and the roadmap; no disabled menu item without a reason |
| E11 | `cmd.closeWindow` | Closing a window is distinct from archiving a tab and is safe with multiple windows |

**Rule:** every command in `CommandCatalog.unimplemented` must either have an owner and a milestone here, or be removed. A permanent "not built yet" menu item is debt.

### WS-F — Security and trust for strangers (P0/P1)

**Outcome:** the safety properties the code already enforces are verified on the artifact a stranger installs, not only in tests.

| ID | Task | Acceptance | Depends |
|---|---|---|---|
| F1 | Decide and document sandbox posture (DEC-1) | The release artifact's entitlements and runtime policy match the decision; the decision records why | DEC-1 |
| F2 | Verify the agent boundary on the release artifact | Tier-2 off by default; CDP off by default; a non-loopback bind is refused; a request without the bearer token is refused; a file navigation is denied without confirmation | A1 |
| F3 | Verify per-profile isolation end to end | A session bound to the agent profile cannot read or act on a personal-profile tab; sharing is explicit and expires on disconnect | A1 |
| F4 | Verify audit and token properties | The audit file contains digests, not page text; the token is never written to disk or a log; session caps and rate limits hold | A1, B3 |
| F5 | Add a threat-model review gate to releases | A release cannot be published without the checklist: new endpoints, new entitlements, new network calls, new persisted fields | A1 |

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
```

### Milestones

| Milestone | Contents | Exit criterion |
|---|---|---|
| M0 — Decisions | DEC-1–DEC-5, C1, F1 | Every decision has a written answer and an owner |
| M1 — Shippable | A1, A2, B1, B3, F1–F4 | A notarized app installs and runs on a clean Mac; CI enforces the gates; logs and boundary checks are present |
| M2 — Updatable | A3, A4, A5, A6, B2 | An installed copy detects, verifies, and applies an update |
| M3 — Sellable | C2–C5, E1–E5 | A stranger can buy, activate, use two windows, print, and save; Settings has no dead purchase path |
| M4 — Measurable | B4, B5, D1–D5 | Activation and retention are visible, and the privacy statement matches the payload |
| M5 — Complete | E6–E11, B6 | No unowned disabled commands; archive/library/import are built or deleted |

**First release gate:** M1 + M2 + M3. M4 and M5 can follow the first paying release, but M4 should precede any paid marketing push.

---

## 5. Verification

The plan is done when these can be run by someone who did not write the code. Each is a release-gate command, not a checklist item.

| Check | Command / evidence | Pass condition |
|---|---|---|
| Build and gates | `./scripts/check.sh` | Seam, ambush fixtures, build, tests all pass |
| Test suite | `swift test` | 0 failures; executed count matches the gate's number |
| Notarization | `scripts/release.sh --notarize` with real credentials | `spctl` accepted; stapler valid |
| Clean install | Fresh user account or clean Mac | Launch, render, agent connect, quit |
| Update | Check for Updates against the feed | Detects a newer version, verifies signature, applies it |
| Boundary | `swift test --filter PolicyEngine`, plus a live no-token request to the tier-2 listener and a file-navigation attempt | Defaults off; token required; denials are explicit; no cross-profile read |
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
2. Run A1 with real credentials and record every failure; this is the longest-lead item and it validates G10.
3. Land B1 (CI running `scripts/check.sh`) so the rest of the work cannot regress silently.
4. Land B3's logging facade and the first five categories before adding monetization, so purchase and update failures are diagnosable.
5. Cut the E1 design note (controller-per-window) before touching `cmd.newWindow`.

---

## 9. Evidence base

This plan is derived from the code and runtime audit of 2026-10-28: `Package.swift`; 308 Swift files under `Sources` and `Tests`; `scripts/check.sh`, `scripts/release.sh`, `scripts/test-count.sh`, and the entitlement files; `swift build`; `swift test` (735 XCTest + 798 swift-testing, 0 failures); `spctl` on `dist/CrabScape.app`; and a launch of the bundle with a scratch support directory driven through `crab open_tab`, `wait_for_navigation`, and `get_page_text`. Markdown documents were not used as evidence for the gap findings; they are referenced only where this plan needs to point at an existing contract.
