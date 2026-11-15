import EngineBridge
import Foundation

/// A call reduced to what a decision needs.
///
/// **There is deliberately nowhere to put page content.** A page writes its own titles and URLs, and
/// a decision that could see them would be influenceable by whatever the agent just read — which is
/// the whole attack (`AGENT-SURFACE.md` §11.2, L1). Every field below is an *input the caller chose*
/// — a catalogue name, a verb, ids, the destination of a requested navigation — and none is a value
/// the browser returned. A type with nowhere to put page text is a stronger guarantee than a rule
/// saying not to pass it, because there is nothing to enforce and nothing for a later edit to forget;
/// `PolicyEngineTests` reflects over this type and fails if a field appears that is not on that list.
public struct PolicyRequest: Sendable, Equatable {
    /// A name from ``ToolCatalog``. An identifier, never free text: the catalogue either knows it or
    /// does not, and the engine cross-checks it against that catalogue before deciding.
    public var tool: String
    /// The capability the caller believes the call needs. The caller does not get to choose it
    /// authoritatively — see ``PolicyEngine/evaluate(_:grant:)`` — it is checked, not trusted.
    public var capability: SessionGrant.Capability
    /// The profile the call names, or `nil` for "the session's own profile". `nil` is not "any
    /// profile": a request that names none inherits the session's, which is what keeps an agent on the
    /// profile it was bound to rather than free to roam.
    public var targetProfileID: EngineProfileID?
    /// The destination a navigation was asked to reach, carried because a file navigation cannot be
    /// judged without it. It is the one field a page could have influenced, and it is deliberately
    /// **not** branched on by the engine: a hostile destination still meets the same capability and
    /// profile checks as any other, so influence over a URL never buys influence over the decision.
    public var targetURL: URL?
    /// Whether the call would open more than one tab. Recorded so a future bulk-action rule has
    /// somewhere to look without a type change; no current rule reads it, and none should until a
    /// bulk verb exists to justify one.
    public var opensMultipleTabs: Bool

    public init(tool: String, capability: SessionGrant.Capability,
                targetProfileID: EngineProfileID? = nil, targetURL: URL? = nil,
                opensMultipleTabs: Bool = false) {
        self.tool = tool
        self.capability = capability
        self.targetProfileID = targetProfileID
        self.targetURL = targetURL
        self.opensMultipleTabs = opensMultipleTabs
    }
}

/// The decision shape is serializable on purpose (`AGENT-SURFACE.md` §12, decision D2): if policy ever
/// has to be authored by a third party or audited externally, the thing exported is this, and it has
/// to survive the trip. The conformance is declared separately rather than on the type so the frozen
/// declaration stays the contract the other lanes wrote against.
extension PolicyRequest: Codable {}

/// What the engine decided. Three outcomes, and the interesting ones carry a reason — a decision that
/// cannot be explained cannot be acted on, and the operator will route around it.
public enum PolicyDecision: Sendable, Equatable {
    case allow
    /// Denied, with the missing capability named so the caller can ask for it rather than guess.
    case deny(missing: SessionGrant.Capability, reason: String)
    /// L3's hook. Nothing consumes this yet — no L3 verb is carried out in this pass — but the
    /// engine models it now so the dangerous verbs do not have to be retrofitted with a third outcome
    /// once they land. **It is not an allow.** A caller that treats everything which is not `.deny` as
    /// permission would run the verb, so the discriminator between "yes", "no" and "ask the user" is
    /// explicit rather than implied by the absence of a refusal.
    case requireConfirmation(reason: String)
}

/// The wire shape of a decision is written out rather than synthesized, because it is the one part of
/// this boundary meant to leave the program: an exported decision has to mean the same thing to a
/// reader that never saw this Swift, and a synthesized shape could change under a compiler upgrade
/// without anyone deciding that it should. Keys are stable: `decision`, plus `missing`/`reason` where
/// the outcome carries them.
extension PolicyDecision: Codable {
    private enum CodingKeys: String, CodingKey { case decision, missing, reason }
    private enum Outcome: String, Codable { case allow, deny, requireConfirmation }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .allow:
            try container.encode(Outcome.allow, forKey: .decision)
        case .deny(let missing, let reason):
            try container.encode(Outcome.deny, forKey: .decision)
            try container.encode(missing, forKey: .missing)
            try container.encode(reason, forKey: .reason)
        case .requireConfirmation(let reason):
            try container.encode(Outcome.requireConfirmation, forKey: .decision)
            try container.encode(reason, forKey: .reason)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Outcome.self, forKey: .decision) {
        case .allow:
            self = .allow
        case .deny:
            self = .deny(
                missing: try container.decode(SessionGrant.Capability.self, forKey: .missing),
                reason: try container.decode(String.self, forKey: .reason)
            )
        case .requireConfirmation:
            self = .requireConfirmation(reason: try container.decode(String.self, forKey: .reason))
        }
    }
}

/// The denial as an `Error`, so the broker can `throw` a decision without inventing a message per call
/// site. The description repeats the missing capability in words an operator can act on; a denial they
/// cannot act on is a denial they will work around by disabling the boundary.
public enum PolicyDenial: Error, CustomStringConvertible, Equatable {
    case denied(missing: SessionGrant.Capability, reason: String)
    case confirmationRequired(reason: String)

    public var description: String {
        switch self {
        case .denied(let missing, let reason):
            "Denied: \(reason) This session does not hold '\(missing.rawValue)'. It has to be on the grant before the call is made (`AGENT-SURFACE.md` §6) — an approval granted after the fact is not an authorization."
        case .confirmationRequired(let reason):
            "Confirmation required: \(reason) This session holds the capability, but `AGENT-SURFACE.md` §12 puts this behind L3, so it needs the person's approval — and this call was not approved."
        }
    }
}

extension PolicyDenial: Codable {}

/// The L0 authorization boundary (`AGENT-SURFACE.md` §12): deterministic policy evaluated on every
/// call against the session grant. It is the boundary; nothing else is (§12.1). Detection layers raise
/// cost, and the harness's own approvals are a client's courtesy, but this is where a call is actually
/// allowed to happen or not.
///
/// Pure by construction and by intent: no I/O, no clock, no globals, no mutable state. A decision that
/// depended on when it ran or on what ran before it could not be reasoned about by the person
/// approving it, could not be replayed from an audit record, and could not be a test called a thousand
/// times without setup. Everything it needs is in the two arguments.
public struct PolicyEngine: Sendable {
    public init() {}

    /// The verbs `AGENT-SURFACE.md` §12 places behind L3 — the layer that asks the user — regardless
    /// of what a grant holds. Kept as one list rather than an `if` inside the evaluator, so "which
    /// verbs need a human" is a fact a test reads instead of a condition a later edit can invert.
    static let verbsNeedingConfirmation: Set<SessionGrant.Capability> = [.navigateFile, .executeScript]

    /// Rules, in the order they are applied. Deny is the default and every rule is a check that has to
    /// be passed rather than an exception carved out of an allow.
    public func evaluate(_ request: PolicyRequest, grant: SessionGrant) -> PolicyDecision {
        // Navigation is not a script-execution or OS-launch escape hatch. Refuse unsafe schemes
        // even when a session holds every capability; the surface serves no such operation.
        if let url = request.targetURL, !Self.supportsNavigation(to: url) {
            return .deny(missing: .executeScript, reason: "The agent surface cannot navigate to this URL scheme.")
        }
        // Rule 6, enforced rather than assumed: the catalogue's mapping is the authority for what a
        // tool requires, so a request that pairs `list_downloads` with a `download` authority — or any
        // other pairing the catalogue disagrees with — is refused instead of evaluated. A caller who
        // could pick the capability would pick one it holds, and the boundary would be a suggestion.
        // Only a tool the catalogue knows is cross-checked, so a verb that does not exist yet is still
        // decided on its capability. For `navigate` the catalogue's answer depends on the destination
        // that travels in the request: a `file:` target resolves to `navigate:file` (see
        // ``requiredCapability(for:)``), so a caller cannot declare the tab capability to reach a
        // local file.
        if let required = Self.requiredCapability(for: request), required != request.capability {
            return .deny(
                missing: required,
                reason: "\(request.tool) requires '\(required.rawValue)', but the request declared '\(request.capability.rawValue)'. A capability the caller chooses is not an authorization."
            )
        }

        // Rule 2. The grant is the only thing that confers authority (`AGENT-SURFACE.md` §11.2), and
        // the denial names what is missing so the agent can ask for it instead of guessing (§6).
        guard grant.permits(request.capability) else {
            return .deny(
                missing: request.capability,
                reason: "\(request.tool) needs '\(request.capability.rawValue)', which this session's grant does not hold."
            )
        }

        // Rule 3, the one that protects the user's identity. Checked *after* the capability check and
        // still enforced when the capability is held: per-profile scoping is not something a
        // capability unlocks (§6, locked decision 4), so holding `act:profile` does not let a session
        // reach another profile's tabs — that needs a session bound to the profile.
        if let target = request.targetProfileID, target != grant.profileID {
            return .deny(
                missing: .actProfile,
                reason: "\(request.tool) targets profile \(target.rawValue), but this session is bound to \(grant.profileID.rawValue). A session sees one profile and no other (`AGENT-SURFACE.md` §6), and '\(SessionGrant.Capability.actProfile.rawValue)' is the capability that governs profile authority rather than a key to another profile."
            )
        }

        // Rule 4. Reached only when the capability is held — otherwise rule 2 already denied. These
        // two are never `.allow`, held or not: §12 puts them behind L3, so the best a grant can buy is
        // "the user will be asked". What happens next belongs to the host, not to this engine:
        // `AgentSurfaceHost.call` asks the person through `askPerson` and only an explicit `.approved`
        // proceeds. (This comment used to say nothing performed the verb at all; that went stale when
        // the confirmation branch was wired, and is exactly the drift §4 of `TERMINAL-PANEL.md` flagged.)
        if Self.verbsNeedingConfirmation.contains(request.capability) {
            return .requireConfirmation(
                reason: "\(request.tool) uses '\(request.capability.rawValue)', which `AGENT-SURFACE.md` §12 keeps behind L3 no matter what the grant holds."
            )
        }

        return .allow
    }
}

extension PolicyEngine {
    static func supportsNavigation(to url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https", "http": return url.host() != nil
        case "file", "data": return true
        case "about": return url.absoluteString.lowercased() == "about:blank"
        default: return false
        }
    }
    /// The one capability each catalogue tool requires. Every tool maps to exactly one, and none is
    /// exempt — an exempt tool, `capabilities` say because it only reports the grant, would be a hole
    /// in the boundary: the boundary has to be something every call passes through, not something a
    /// harmless-looking call can walk around. `PolicyEngineTests` asserts this table covers every name
    /// in ``ToolCatalog/readOnly``, so adding a tool without a mapping fails the tests rather than
    /// quietly shipping an ungated verb.
    ///
    /// Read tools are mapped to read capabilities only. `list_downloads` needs the browser model, not
    /// ``SessionGrant/Capability/download`` (the authority to *start* a download); `list_profiles`
    /// needs the browser model, not ``SessionGrant/Capability/actProfile`` (the authority to *change*
    /// profiles, which is how a session reaches the user's logged-in identity). Mapping either to the
    /// act verb would force a read-only grant to hold a dangerous capability in order to read, which is
    /// the opposite of least privilege — and the reason `SessionGrant.readOnly` can honestly be one
    /// capability.
    ///
    /// The acting verbs map to the capability that authorizes the reach — `act:tabs(own)` for the five tab
    /// verbs, `read:page` for the three page-content reads, and `act:page` for the two page-acting verbs —
    /// so a session that may act holds a capability for every verb it may call and no verb is allowed by
    /// omission. `navigate` is the one row whose required capability is not fixed by its name: a `file:`
    /// destination resolves to ``SessionGrant/Capability/navigateFile`` instead. The table names the
    /// ordinary case because a tool is a single row in `tools/list`; the scheme is resolved by
    /// ``requiredCapability(for:)``.
    public static func capability(forTool tool: String) -> SessionGrant.Capability? {
        toolCapabilities[tool]
    }

    /// The capability a **call** requires, which for `navigate` is not a function of the tool name
    /// alone. `AGENT-SURFACE.md` §12 puts a `file:` navigation behind L3 as `navigate:file`, while an
    /// ordinary web navigation is just `act:tabs(own)`, so the scheme the request already carries
    /// selects which check applies.
    ///
    /// The scheme is read and never trusted: it decides *which* capability is demanded, and that demand
    /// then runs through the same rules as any other call. A hostile page that could steer a navigation
    /// to `file:` does not buy a weaker decision — it gets the stricter one, and one it cannot satisfy
    /// by declaring `act:tabs(own)`, because rule 6 compares this resolved requirement rather than the
    /// capability the caller declared. A tool the catalogue does not know returns `nil`, exactly as
    /// ``capability(forTool:)`` does, so an uncatalogued verb is still decided on its capability alone.
    static func requiredCapability(for request: PolicyRequest) -> SessionGrant.Capability? {
        guard let mapped = capability(forTool: request.tool) else { return nil }

        // The rule is about the **destination, not the tool name** — and that distinction was a real
        // hole until this was run rather than reasoned about: `navigate` to `file:` was denied while
        // `open_tab` to `file:///etc/hosts` was **allowed**, because the check named one tool. Opening
        // a local file is the same reach as navigating to one, and arguably greater, since it needs no
        // existing tab. So *any* tool that can carry a URL is subject to it, which is also what keeps
        // a future URL-taking verb from being born with the hole.
        //
        // Case-insensitive: `URL` does not promise to lowercase a scheme, and `FILE:` is the same
        // scheme as `file:` to everyone but a string comparison.
        if request.targetURL?.scheme?.lowercased() == "file" {
            return .navigateFile
        }
        return mapped
    }

    private static let toolCapabilities: [String: SessionGrant.Capability] = [
        "list_windows": .readSidebar,
        "list_spaces": .readSidebar,
        "list_tabs": .readSidebar,
        "get_tab": .readSidebar,
        "get_active_context": .readSidebar,
        "list_profiles": .readSidebar,
        "search_history": .readSidebar,
        "list_downloads": .readSidebar,
        "capabilities": .readSidebar,
        // The session's own journal is a read of the browser's record of this session, not page
        // content. A reader may see what it did; it cannot see another session's file.
        "get_journal": .readSidebar,
        "get_cooperation": .readSidebar,
        "list_work": .readSidebar,
        "submit_work": .askUser,
        // Product feedback is the same reach as `ask_user`/`report_activity`: a message from the
        // session to the app's operator, not a change to the browser and not a page read. Reusing
        // `ask:user` rather than minting a new capability keeps the grant a person approves honest —
        // "this session may talk through the app" — and keeps a read-only observer from filing.
        "send_feedback": .askUser,
        // Binding the transport to one page's chat is a **session-level change**, not a read: it
        // decides which thread every later call sees. It therefore needs an acting capability, so
        // the read-only observer socket cannot select a page (FIELD-NOTES-6 N5, I3). The acting
        // grant already holds `act:page`; a pure read-only grant does not.
        "select_page_session": .actPage,
        "get_person_turns": .askUser,
        "answer_turn": .askUser,
        // A blocking read of a tab's navigation state. `read:sidebar`, the same capability as the other
        // navigation-state reads (`get_tab`, `list_tabs`): it reports what a tab is doing, and a
        // read-only session may do that. It blocks, but blocking is not acting.
        "wait_for_navigation": .readSidebar,
        // The same navigation-state read, generalised: it waits for the tab to be `settled` or `loading`,
        // both of which are `EngineNavigationState.isLoading`. Still `read:sidebar`, still a read, and its
        // vocabulary is the whole of what the engine reports — richer states are refused at the catalogue
        // rather than mapped here.
        "wait_for_load_state": .readSidebar,
        // The acting verbs — the first that change the browser. Open, navigate, close, pin and move a
        // tab this session opened all need `act:tabs(own)`. The `(own)` scope names which tabs may be
        // touched, and the request does not carry a tab's provenance, so the engine's part is that the
        // verb cannot be called at all without the capability; keeping the call to the session's own
        // tabs is the host's job when it resolves a target. `get_page_text` is a read of page content
        // and needs `read:page`.
        "open_tab": .actTabsOwn,
        "open_split": .actTabsOwn,
        "navigate": .actTabsOwn,
        "close_tab": .actTabsOwn,
        // The bulk form of `close_tab`: the same reach, a larger count. The limit (50) is the
        // catalogue's; this mapping is what makes the reach visible (FIELD-NOTES-12 §8).
        "close_tabs": .actTabsOwn,
        "close_split": .actTabsOwn,
        "pin_tab": .actTabsOwn,
        "move_tab": .actTabsOwn,
        // Navigation and view verbs. All are changes to a tab this session owns: reloading, stopping a
        // load, stepping through history, zooming and choosing a pane's width are the same reach as
        // `navigate` — the tab's own presentation — and none touches another profile's tab.
        "reload": .actTabsOwn,
        "stop": .actTabsOwn,
        "go_back": .actTabsOwn,
        "go_forward": .actTabsOwn,
        "set_zoom": .actTabsOwn,
        "set_pane_width": .actTabsOwn,
        "cycle_pane_width": .actTabsOwn,
        "restore_last_closed": .actTabsOwn,
        "get_page_text": .readPage,
        // A screenshot is the same reach as the text read: the page's own rendering, returned to the
        // caller. Pixels are not a lower authority than prose — they are the same untrusted surface —
        // so this is `read:page` and not an acting capability.
        "screenshot": .readPage,
        // The distilled DOM is page *structure*, read from the page and labelled `pageContent` — the same
        // authority as `get_page_text`, because it is the same reach: a page's own titles, headings and
        // (page-chosen) link targets. It is a read, so it needs `read:page` and not `act:tabs(own)`.
        "get_distilled_dom": .readPage,
        // The document outline is the same reach as the distilled read — the page's own tags, classes,
        // labels and text, plus where it laid them out. It exists for controls that offer no handle,
        // not for a wider authority, so it is `read:page` exactly as the other reads are.
        "get_dom_outline": .readPage,
        // The addressable element list is read *from* the page — its own element text, roles and
        // layout — so it is the same reach as the other two page reads and needs `read:page`. It is the
        // raw material `click`/`type_text` will use, but this verb only *lists*; the acting comes later
        // and will carry an act capability of its own rather than borrowing this one.
        "get_element_handles": .readPage,
        // The field read is the same reach as the other page reads — a value the page kept — and the
        // password/file refusal is the page script's, so it needs no new capability.
        "get_field": .readPage,
        // A table's rows are page content: the headers, the cell text and the spans are all the page's
        // own, and the read observes without touching the page. It is the row-aware form of the scoped
        // element read — a narrower question, not a wider authority — so it is `read:page`.
        "read_table": .readPage,
        // A literal search of a page's own rendered text: the snippets it returns are the page's
        // words, and the search observes without touching the page. Same reach as the reads above, so
        // `read:page`. It is deliberately not an acting capability even though it can *write a file*:
        // the file is this session's own scratch copy of what it was already allowed to read, it is
        // mode 0600, and it dies with the session — a write into our own directory is not a change to
        // the browser, a page, or anyone else's data.
        "grep_page": .readPage,
        // The page's own console output is page content: every line a script wrote, with no more
        // authority than the text read beside it. It observes and cannot act, so `read:page`.
        "get_console": .readPage,
        "get_dialog": .readPage,
        "get_surfaces": .readPage,
        "handle_dialog": .actPage,
        // Cancelling a person-owned surface changes what the browser is waiting on, but grants
        // nothing and supplies no file or credential; it is page-scoped acting, not a new consent.
        "cancel_surface": .actPage,
        "select_option": .actPage,
        "list_frames": .readPage,
        // The selector wait is the same reach as `get_element_handles`, asked repeatedly until the element
        // appears: the handle, role and box it returns are the page's own, so it needs `read:page` and not
        // an acting capability — it only observes what is there, it does not act on it.
        "wait_for_selector": .readPage,
        // The content-quiet and rows waits are the same reach as `wait_for_selector`: they ask
        // the page repeatedly what it is doing and act on nothing. The quiet wait's evidence
        // (title/URL) is page-authored exactly as the navigation wait's; the rows wait's counts
        // are ours. Neither is an acting capability — a pure read-only grant may observe both.
        "wait_for_content_quiet": .readPage,
        "wait_for_rows": .readPage,
        // The page-acting verbs — click and type — reach the *page* rather than the browser's model, so
        // they need `act:page` and not `act:tabs(own)`. The two are separate authorities: a capability to
        // change which tab exists is not the same as a capability to drive the page in one. Like the tab
        // verbs, `(own)` scoping is the host's job when it resolves the target — the element's tab — so a
        // session cannot ask to act on a page without holding this, and cannot reach a tab it does not own.
        "click": .actPage,
        "type_text": .actPage,
        "fill": .actPage,
        // The field write is a page action like fill, but by selector rather than handle: it changes
        // the page's own state and has no undo entry, so it takes `act:page`.
        "set_field": .actPage,
        // A checkbox write is the same reach as `set_field`: it changes the page's own state and
        // has no undo entry. The guard that it is a checkbox is the engine's, not an extra grant.
        "check": .actPage,
        // A saved credential is spent under its own capability, never under the
        // acting grant. The host additionally requires the credential's origin to
        // equal the live tab's origin, so `use:secret` widens *what* a session may
        // type, not *where* it may type it.
        "fill_secret": .useSecret,
        "upload_file": .uploadFile,
        "press_key": .actPage,
        "scroll": .actPage,
        // Same reach as `scroll`: it moves the page's own viewport, and the re-derivation behind it
        // changes no node. It is `act:page` because a page that moves under a person is an action,
        // not a read, even when the caller only wanted to see something.
        "scroll_into_view": .actPage,
        // Point addressing. `element_at_point` is a read — it observes what the page renders at a
        // coordinate and acts on nothing. `click_at` is the acting counterpart, and it is the only
        // verb that can drive a surface with no addressable controls, so it takes exactly the same
        // authority as `click` rather than a wider one.
        "element_at_point": .readPage,
        "click_at": .actPage,
        // The conversation verbs (AGENT-SURFACE.md §8, human-in-the-loop). All three are one reach —
        // talking to the person — so all three need one capability, `ask:user`: the authority to
        // interrupt the person, which is separate from the authority to drive the browser. `ask_user`
        // and `request_permission` block on the person's answer, and `report_activity` tells them what
        // the agent says it is doing; none of the three acts on the browser, and `request_permission`
        // can only *ask* for an authority — the person is what grants it, never the capability itself.
        "ask_user": .askUser,
        "request_permission": .askUser,
        "report_activity": .askUser,
        // The multi-step executor (WS-J, DEC-25). Deliberately the **weakest** capability, not some
        // union of what its steps might need: `run` itself changes nothing, and every step's own
        // requirement is judged separately — before any step dispatches, in the host's union check —
        // so a stronger mapping would only deny a bare `run` for powers it does not use. The weak
        // mapping is what makes escalation structurally impossible: the envelope can never add
        // authority its steps do not each already carry, so a `read:sidebar` session that could not
        // call `navigate` cannot call it as a step either.
        "run": .readSidebar,
    ]
}
