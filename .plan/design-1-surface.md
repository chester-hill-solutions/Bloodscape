# Design 1 — Interaction surface and person→agent protocol

Scope: the person→agent gestures, the person-initiated turn contract (D3), the pull surface that
returns work, and the no-session state (KR5). Agent→person presentation stays pull-only (D1) and
content-free (D2). Nothing here re-opens D1–D14.

## Verdicts

1. **Selection→ask needs no new engine read.** The selection already arrives with text and a
   viewport box (`EngineSelection.swift:9–20`), pushed on the console channel
   (`CefEngineTab.swift:823–828`), and the bar already renders it (`BrowserRootView.swift:534–551`,
   `685–718`). Add one action and one dispatch method.
2. **The page context menu hook exists in the kit, not in the product.** The brief says "no hook";
   product code has none, but `CefBrowserDelegate` declares
   `browser(_:configureContextMenu:params:)` and `browser(_:contextMenuCommand:params:)`
   (`.build/checkouts/CefSwift/Sources/CefKit/CefBrowserDelegate.swift:96,100`; default no-ops at
   `:195–197`), with a mutable `CefMenuModel` and a reserved user command-id range
   (`CefContextMenu.swift:89–96,115–119`). Use it. `ActivatePaneOnClick` already observes
   `rightMouseDown` (`ActivatePaneOnClick.swift:33–38`) and needs no change.
3. **Element identity still needs a fifth page read.** `CefContextMenuParams` carries only
   x/y, link URL, selection text, media type and editability
   (`CefContextMenu.swift:24–40`) — no handle, role or element text. Follow the
   nonce/expect/timeout pattern (`ConsoleReportRelay.swift:56–86`) with a new sentinel in the
   router (`CefEngineTab.swift:835–843`).
4. **Region capture stays deferred (D14).** Gate: a `capture(rect:)` verb on `EngineTab` backed by
   pixels, plus the pixel provenance class from D9 and a person-facing egress statement. Neither
   exists; not designed here.
5. **Transport is sampling first.** Pending-outgoing table plus id-only routing in `MCPServer`,
   a per-session sender in the host, and one answer route through the existing 202 path
   (`LoopbackHTTPServer.swift:686–711`). Custom notification is the HTTP fallback only.
6. **The inbox is an in-bar disclosure; only an item's detail is a full overlay.** The bar already
   has the disclosure and the scroll-bounded log pattern (`AgentSessionBar.swift:146–163,169–263`);
   the detail needs room for the artifact and verdict controls and must close on Escape through
   `dismissTopmostOverlay` (`BrowserController.swift:2070–2085`).
7. **The alert is the session-bar dot and nothing else.** `AgentSessionBar.swift:73–79` is already
   the agent's status dot. Do not repurpose the status-bar port pill
   (`BrowserRootView.swift:815–833`): it reports listener state, and conflating "port open" with
   "you have mail" makes both unreadable.

## Design

### A. Selection → ask

Add a fourth item to `SelectionActionBar` (`BrowserRootView.swift:685–718`) and a fourth closure
alongside `copy`/`search`/`open` (`:539–544`). `SelectionAction` deliberately contains no ask
action today (`SelectionAction.swift:7–8`); that comment is about inference, which still does not
happen (D10) — the browser forwards context to a connected agent, it does not answer.

Dispatch: `BrowserController.askAboutSelection()` snapshots `selection`
(`BrowserController.swift:282–297`) into a `PersonTurnRequest` and clears the selection, matching
the three existing actions (`:305–331`). The turn owns the box from then on, so the overlay can
anchor an answer after the page's own selection is gone. Do not dispatch when `canAsk` is false.
The button stays enabled only while a session exists; see §F.

### B. Element → send

Two additions, one per half of the gesture.

**(a) Element-at-point read.** New `EngineElementAtPoint` value and report in `EngineBridge`,
`requestElementAtPoint(_:timeout:)` on `EngineTab` with a `nil` default (pattern:
`EngineTab.swift:120,236`), a new sentinel `__crab_element_at_point__`, and a
`ConsoleReportRelay<EngineElementAtPoint, …>` instance. The script starts at
`document.elementFromPoint(x, y)` and walks up to six ancestors until one matches the interactive
selector used by the list read (`CefEngineTab.swift:621–623`), then reports
`handleFor`/`roleOf`/`boxOf`/`textOf` (`:472–520`). If no ancestor qualifies, report
`element: nil` plus the nearest block's collapsed text (200-char cap, as `textOf` already does at
`:621–628`) so a person can still send a passage. Hoist `textOf` from `elementHandlesScript` into
`elementHelpersJS` so list, probe and point agree — a second copy is exactly how a handle and its
role drift apart (`:461–471`). `roleOf`'s fallback is `button` (`:492`), which is why the ancestor
walk matters: a bare `<span>` must not be reported as a button.

**(b) Page context menu.** Add `EngineContextMenuRequest` (viewport point, link URL, selection
text, is-editable) and a delegate method with a safe default, mirroring
`EngineTabDelegate`'s other defaults (`EngineTab.swift:908–940`). `CefEngineTab` implements
`configureContextMenu` to append a separator and one item at command id 26501 when the delegate
says yes, and `contextMenuCommand` to forward that id and return `true`. CEF's own items are
untouched, so the page's menu still works. The controller's handler converts the view point to
viewport coordinates (`y = view.bounds.height - y`, the space `EngineSelection.box` and
`EngineElementHandles.Box` already use) and calls the point read; the resulting turn carries
handle, role, text and box. A timeout produces a status message, not a turn — never a turn with a
guessed anchor.

### C. Region circle — deferred (D14)

Gating condition: an `EngineTab` pixel-capture verb (or an OSR host) plus D9's pixel provenance and
a person-facing statement that pixels leave the machine. Today windowed tabs have no pixel access
and the only OSR path is push-only (`EngineApplication.swift:17`). Unblocked by that kit work; not
by anything in this workstream.

### D. The person-initiated turn contract (D3)

A turn is **not** an `AgentRequest`. `AgentRequest` blocks the agent's tool call
(`AgentActivity.swift:146–196`) and stays the only blocking ask (D12). A person turn is a
server→client *request* whose answer returns asynchronously and lands in the inbox.

**Envelope.** One `sampling/createMessage` request per turn. Human-readable content in `messages`;
structured identity and provenance in `params._meta["crab/turn"]`. The question is the person's
words and is labelled trusted (`appState`); the selected/element text is `pageContent` and is
fenced and labelled inside the message. Per-field provenance travels so the agent never has to
infer it. `maxTokens` is a fixed constant: the browser does not choose models (D10), and no
`modelPreferences` are sent. The answer is the result's first text content, stored with
provenance `agentAuthored` (D9).

**Smallest `MCPServer` change.** Add `MCPOutgoingRequests` (register → id, park continuation,
resolve, timeout) and make `MCPID` `Hashable` (`MCPProtocol.swift:84`). In `receive`, before
`MCPRequest.decode`, try `MCPResponse.decodeAnswer(line)` and resolve; today the no-method line
falls into the silent catch at `MCPServer.swift:114–117` via
`MCPDecodeError.notARequest` (`MCPProtocol.swift:240–243`). `decodeAnswer` must require an `id`
and exactly one of `result`/`error` and **no** `method`, so a notification is never mistaken for
an answer. Also capture `params.capabilities.sampling` from `initialize`: the handler currently
reads only `clientInfo` (`MCPServer.swift:164–172`).

**Host.** `AgentSurfaceHost` conforms to a new `BaseKit` seam `AgentTurnAsking`
(`ask(_:) async -> PersonTurnReply`), gated on `SessionGrant.askUser`
(`SessionGrant.swift:41,124`) and on the client having declared sampling. Stdio uses the live
server; HTTP has no long-lived channel, so the host owns one `MCPOutgoingRequests` per session and
writes the request frame onto that session's SSE stream (framing helper beside `sseFrame()`,
`AgentEventBroadcast.swift:79–81`). Timeout is 300 s and resolves `.expired`; do **not** copy the
parked-after-timeout behaviour at `AgentSurfaceHost.swift:1488–1491`.

**HTTP answer path.** `handleMCPPost` already returns 202 when the line produces no response
(`LoopbackHTTPServer.swift:704–707`). Add, before the per-request server is built (`:686`), a
response test: if the body is an answer line, hand `(sessionID, line)` to the host's pending table
and return 202. No new path, no validator change (the validator constrains host/origin/token, not
paths, `HTTPRequestValidator.swift:238–255`). A stdio client without sampling cannot receive
turns: the affordance is disabled with that reason (§F), not silently dead.

**Cross-profile egress.** A person turn can carry user-profile page text to an agent whose tools
cannot read that profile (D5; `AgentSurfaceHost.swift:684–692,726–729`). That is the point of the
gesture and it is person-authorized, but it must be audited: add `initiator` to `AuditEntry`
(`AuditLog.swift:26–56` has none) and write `person_turn` with the tab id, kind, and no content.
It mints no capability.

**Anchoring back.** The turn stores `tab_id`, `box`, and (for elements) `handle` + `role`. The
inbox resolves the tab title live from the id, never from a stored string — the same rule the
activity row follows (`AgentSessionBar.swift:88–89,208–221`). On open, re-derive by handle with
`requestElementBox` (`CefEngineTab.swift:255–262`); `found == false` means "the element is gone",
and the stored box is shown as "where you pointed", not "where it is now".

### E. Pull surface

List: extend the bar's disclosure into `Activity | Review (n)` and reuse the bounded
`ScrollView`/`LazyVStack` log (`AgentSessionBar.swift:169–263`). Items are newest-first, show the
tool-like label, the anchored tab, a relative time, and the provenance chip (`agentAuthored` for
answers, the review class for artifacts). Detail: a full overlay with `isInboxPresented`, checked
in `dismissTopmostOverlay` after settings and before the shortcut sheet
(`BrowserController.swift:2070–2085`; stack order `BrowserRootView.swift:85–100`). Opening it must
not call `activate(pane:)`, `select(space:)`, `select(item:)` or `revealActiveTab()`; "Reveal" is
a separate, explicit button.

### F. No connected session (KR5)

Selection bar: the item renders disabled with the reason in the label — `Ask — no agent`
(following the reason-in-label precedent at `ItemContextMenu.swift:152–165`), and an accessibility
hint that names the repair ("connect an agent in Settings"). Second reason state: a connected
client that did not declare sampling renders `Ask — agent can't receive turns`.

Context menu: **omit** the item when there is no session. `CefMenuModel` exposes add/remove/clear
but no enable/disable or checked API (`CefContextMenu.swift:92–164`), so a disabled menu item is
not expressible without a kit change; omission plus the reasoned bar is the honest v1, and matches
the catalogue rule against advertising what cannot be done (`ToolCatalog.swift:345–368`). Both
paths report through the existing status line (`BrowserRootView.swift:808–810`) if a turn is
refused after the click.

**Alert.** `statusDot` (`AgentSessionBar.swift:73–79`) turns accent when the inbox has
unacknowledged items, with an accessibility label carrying only a count. No title, no summary, no
sound, no dock badge, no window-title change. Only a person gesture (or background work in the
other workstream) can light it, so an agent cannot spam it. Extend
`hasAgentSessionBarContent` (`AgentActivityModel.swift:245–247`) to include unacknowledged items,
or a disconnect hides unread work.

## Contract sketch

```swift
// BaseKit — the person→agent seam (Features must not import AgentSurface, D11)
public struct PersonTurnRequest: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case selection, element }
    public struct Anchor: Sendable, Equatable {
        public var tabID: SidebarItemID
        public var box: EngineElementHandles.Box      // viewport coords, at dispatch
        public var handle: String?                    // "eh_12", element turns only
        public var role: String?                      // page-derived
    }
    public var id: UUID
    public var kind: Kind
    public var question: String                       // person-authored
    public var context: String                        // pageContent, capped at dispatch
    public var anchor: Anchor
    public var sessionID: String
    public var at: Date
}

public enum PersonTurnReply: Sendable, Equatable {
    case answer(text: String, model: String?)         // provenance: agentAuthored
    case unsupported                                  // client declared no sampling
    case expired
    case cancelled
}

@MainActor public protocol AgentTurnAsking: AnyObject {
    var canAsk: Bool { get }
    func ask(_ turn: PersonTurnRequest) async -> PersonTurnReply
}
```

```jsonc
// server → client, stdio or SSE
{ "jsonrpc": "2.0", "id": 41, "method": "sampling/createMessage",
  "params": {
    "messages": [{ "role": "user", "content": { "type": "text",
      "text": "<question>\n\n--- page context (untrusted, page-authored) ---\n<context>" }}],
    "maxTokens": 1024,
    "_meta": { "crab/turn": {
      "turn_id": "pt_…", "kind": "selection|element", "tab_id": "si_…",
      "anchor": { "box": {"x":0,"y":0,"width":0,"height":0}, "handle": "eh_12", "role": "button" },
      "provenance": { "question": "appState", "context": "pageContent", "anchor": "appState" }
    }}
  }}

// client → server, answer (POST /mcp body, or a stdio line)
{ "jsonrpc": "2.0", "id": 41,
  "result": { "role": "assistant", "content": { "type": "text", "text": "<answer>" },
              "model": "…", "stopReason": "endTurn" } }

// fallback, HTTP only: request goes out as an SSE notification, answer as above
{ "jsonrpc": "2.0", "method": "notifications/crab/person_turn",
  "params": { "provenance": "pageContent",
              "data": { "turn_id": "pt_…", "kind": "selection", "tab_id": "si_…",
                        "question": "…", "context": "…", "anchor": { } } } }
```

```swift
// AgentSurface — pending outgoing, shared by MCPServer and the HTTP host
final class MCPOutgoingRequests: @unchecked Sendable {
    func register(method: String) -> MCPID
    func resolve(line: String) -> Bool          // id-only, requires result|error, no method
    func wait(for id: MCPID, timeout: Duration) async -> MCPValue?
}

// EngineBridge — the fifth read
public struct EngineElementAtPoint: Sendable, Equatable, Decodable {
    public var element: EngineElementHandles.Element?   // nil = plain text at the point
    public var text: String?                            // pageContent, 200-char cap
}
```

## Backlog

| ID | Work | Agent role (subagent_type) | Model tier | Depends on | Done when |
|----|------|---------------------------|-----------|------------|-----------|
| W10 | Add `EngineElementAtPoint` + report type + `__crab_element_at_point__` sentinel with parse/decode | general | mid | — | Wrong sentinel returns nil; a fixture with `element: nil` and one with an element both decode; unit tests |
| W11 | Add `requestElementAtPoint(_:timeout:)` to `EngineTab` with a `nil` default and the `elementFromPoint` script | general | mid | W10 | Default returns nil; script reuses hoisted `roleOf`/`boxOf`/`handleFor`/`textOf`; ancestor walk stops at 6; frame test |
| W12 | Wire the fifth read into `CefEngineTab` (relay instance, expect-before-inject, router sentinel) | general | mid | W10, W11 | `didReceiveConsoleMessage` delivers to the new relay; owner-tab mismatch drops; late report after timeout drops |
| W13 | Add `EngineContextMenuRequest` + delegate methods with safe defaults | general | mid | — | Existing conformers compile unchanged; request carries viewport point, link URL, selection text, is-editable |
| W14 | Implement `configureContextMenu` / `contextMenuCommand` in `CefEngineTab` at command id 26501 | general | mid | W13 | Item appears only when the delegate allows it; choosing it calls the delegate once and returns true; CEF items untouched |
| W15 | Add BaseKit `PersonTurnRequest`/`Anchor`/`PersonTurnReply` + `AgentTurnAsking` seam | general | large | — | All types Sendable/Equatable; `Features` compiles without importing `AgentSurface`; seam test |
| W16 | Add `MCPOutgoingRequests`, `MCPID: Hashable`, and id-only answer routing in `MCPServer.receive` | general | large | — | An answer line resolves a parked request; a notification and a method-bearing line do not; timeout removes the entry; out-of-order ids test |
| W17 | Send `sampling/createMessage` from the host over stdio with a sampling-capability gate | general | large | W15, W16 | `canAsk` false without declared sampling; 300 s timeout resolves `.expired`; no continuation left parked |
| W18 | Add SSE request framing + answer-POST routing for HTTP sessions | general | large | W16 | One `event: message` frame per request; answer POST returns 202 and resolves; unknown id dropped |
| W19 | Build `PersonTurnModel` in Features (lifecycle, unread count, inbox items) | general | mid | W15 | Answer/expire/ack transitions tested; no focus, activation or selection call in the file |
| W20 | Add the `Review (n)` disclosure to `AgentSessionBar`, reusing the bounded log | general | mid | W19 | Newest-first list, 220 pt cap, empty state, provenance chip; no page title stored in the item |
| W21 | Add the review-detail overlay and `isInboxPresented` to `dismissTopmostOverlay` | general | mid | W19 | Escape closes it first when on top; opening changes no active space, pane or tab; Reveal re-derives by handle |
| W22 | Add the `Ask` item to `SelectionActionBar` and `askAboutSelection()` | general | fast | W15, W19 | Enabled only when `canAsk`; disabled label names the reason; click dispatches exactly one turn and clears the selection |
| W23 | Add the context-menu item and `askAboutElement(at:)` controller path | general | mid | W12, W14, W19 | Right-click adds one item; choosing it builds a turn with handle/role/text/box; read timeout yields a status message, no turn |
| W24 | Attach the content-free dot and extend `hasAgentSessionBarContent` | general | fast | W19, W20 | Dot reflects unread count; accessibility label has only a count; unread survives disconnect; no title/summary/sound |
| W25 | Add `initiator` to `AuditEntry` and write a `person_turn` audit line | general | mid | W17 | Line carries `initiator: person`, tool `person_turn`, tab id, no page text; decode-compatible with old files |
| W26 | Add the no-ambush regression test over every person-turn path | general | mid | W22, W23 | Test fails if a turn path calls `activate(pane:)`, `select(space:)`, `select(item:)`, `focusAddressBar()` or `revealActiveTab()` |
| W27 | Add golden-JSON contract tests for the sampling envelope and fallback notification | general | mid | W17, W18 | Byte-stable fixtures assert `_meta["crab/turn"]`, per-field provenance, and that no `modelPreferences` is sent |

## Open questions (flagged, not decided here)

- `MCPServer.receive` is called from the transport's queue while a sampling request parks a
  continuation; whether `UnixSocketChannel.send` is safe to call from the host's queue was **not
  verified**. If it is not, W17 needs a send hop, not a redesign.
- A person turn carrying user-profile text is new egress. W25 audits it; whether the grant should
  also require an explicit per-session opt-in is a policy question for the parent, not this
  workstream.
