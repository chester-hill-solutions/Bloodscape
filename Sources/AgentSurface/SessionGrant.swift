import EngineBridge

/// What a session may do (`AGENT-SURFACE.md` §6).
///
/// A grant is the **only** thing a decision is made against (`AGENT-SURFACE.md` §11.2): a session is
/// approved once, the grant records what was approved, and every later call is judged against it.
/// Nothing a session reads can add to it — page content is data, not authority — so a grant is
/// deliberately a small inert value with no channel back into it.
///
/// The `Capability` raw values are the wire names. They appear in the `capabilities` tool, in an audit
/// entry and in the plain-language list a user approves, so renaming one is a contract change and not
/// a refactor.
public struct SessionGrant: Codable, Sendable, Equatable {
    public enum Capability: String, Codable, Sendable, CaseIterable {
        /// Read the browser's own model: windows, spaces, tabs, profiles, history and downloads.
        case readSidebar = "read:sidebar"
        /// Read page *content* — distilled DOM, page text, the accessibility tree. No tool needs it in
        /// this pass; it exists so step 6 has a capability to gate on instead of gating on nothing.
        case readPage = "read:page"
        /// Act on a tab this session opened, and on no other.
        case actTabsOwn = "act:tabs(own)"
        /// Act on the *page* inside a tab — click an element, type into it.
        ///
        /// Separate from ``actTabsOwn`` because it is a different reach: that capability changes the
        /// browser's own model (which tab exists, where it points, whether it is pinned), while this one
        /// drives the page a tab is showing. It is scoped to a tab the session already owns, exactly as the
        /// tab verbs are — the boundary ``actTabsOwn`` draws — so it widens *what* a session may do to its
        /// own page, not *whose* pages it can reach.
        case actPage = "act:page"
        /// Ask the **person**: the conversation tools — `ask_user`, `request_permission`,
        /// `report_activity`, and `send_feedback` (`AGENT-SURFACE.md` §8, human-in-the-loop).
        ///
        /// It is one capability for all of them because they are one reach: talking out through the
        /// app. `send_feedback` is product feedback to the app's operators rather than a question to
        /// the person, but it is the same channel and the same absence of browser control — keeping
        /// it separate would mint a capability for one tool. Keeping the family separate from the
        /// acting capabilities is still the point — a session that may drive its own tabs is not
        /// thereby a session that may interrupt the person, and vice versa: a session that may only
        /// ask can change nothing on its own. `request_permission` is why this
        /// is not read-only in `isReadOnly`'s sense below: an approval it records widens what a *later*
        /// call may do, so a session holding it can end up changing the browser by the person's hand.
        case askUser = "ask:user"
        /// Change which profile a session is using. This is the escalation that can reach the user's
        /// logged-in identity, which is why it is granted per session and never by default (§6,
        /// locked decision 4).
        case actProfile = "act:profile"
        case navigateFile = "navigate:file"
        case executeScript = "execute:javascript"
        /// Type a credential the person saved, for the origin of a tab the
        /// session may already act on.
        ///
        /// Deliberately **not** part of the acting grant: driving a page is not
        /// permission to spend the person's passwords on it. The value never
        /// reaches the caller — the tool types it and reports only
        /// `origin/username` — but a session that holds this can still submit a
        /// saved credential to any origin it is already on, so it is granted per
        /// session, by the person, through `request_permission`.
        case useSecret = "use:secret"
        /// Put a file the **person** placed in the agent uploads inbox into a page's file input.
        ///
        /// Deliberately not part of the acting grant. The agent chooses the name, never a path:
        /// only files directly in `<support>/agent-uploads` are readable, so a page cannot talk an
        /// agent into exfiltrating an arbitrary local file. The person controls the inbox, grants
        /// this per session, and the bytes never enter the agent wire — the tool reports the name,
        /// size and MIME type, not the content.
        case uploadFile = "upload:file"
    }

    public enum Transport: String, Codable, Sendable { case stdio, http, person }

    public var capabilities: Set<Capability>
    /// Per-profile scoping (§6): an agent is bound to one profile and cannot see another's tabs.
    public var profileID: EngineProfileID
    public var transport: Transport

    /// Exists so a caller outside this module can build the grants the frozen `readOnly` factory does
    /// not cover — a tighter one for a remote session (§7: "remote sessions get fewer capabilities by
    /// default"), or a wider one after an explicit escalation. Without it, a `Codable` public value
    /// could be decoded but never constructed, which is not a boundary, just an inconvenience.
    public init(capabilities: Set<Capability>, profileID: EngineProfileID, transport: Transport) {
        self.capabilities = capabilities
        self.profileID = profileID
        self.transport = transport
    }

    /// The least a session can hold: the browser-model reads this milestone ships.
    ///
    /// Exactly one capability, because all nine shipped tools are browser-model reads and
    /// ``Capability/readSidebar`` is the capability that names them. The dangerous capabilities are
    /// absent **by construction rather than by omission**: a "read-only" session that held
    /// ``Capability/actProfile`` could switch to the user's own profile, and one that held
    /// ``Capability/download`` could start a download — neither of which is read-only in any sense a
    /// user would recognise when they approved it.
    public static func readOnly(profileID: EngineProfileID, transport: Transport) -> SessionGrant {
        SessionGrant(capabilities: [.readSidebar], profileID: profileID, transport: transport)
    }

    /// A **second, read-only observer** beside the one writer (FIELD-NOTES-6 N5).
    ///
    /// It holds the browser-model reads and the page reads, and deliberately none of ``mutating``:
    /// no tab verbs, no page input, no person conversation, no profile change. The read-only socket
    /// exists so a session that already owns the writer slot can still be inspected; it is not a
    /// second agent that happens to be quiet.
    public static func observer(profileID: EngineProfileID, transport: Transport) -> SessionGrant {
        SessionGrant(capabilities: [.readSidebar, .readPage], profileID: profileID, transport: transport)
    }

    /// The first grant that can **change** the user's browser, rather than only read it.
    ///
    /// Every grant before this one was a read, and a session holding ``Capability/readSidebar`` could
    /// not alter anything a user would notice. ``Capability/actTabsOwn`` is the first capability that
    /// opens, navigates, closes, pins or moves a tab: the browser's state changes and the user's screen
    /// changes with it. That is why a session that may act is a *named, separate* thing instead of a
    /// widening of ``readOnly`` — a user approving "may act on its own tabs" is shown a different list
    /// than one approving "may read", and ``readOnly`` has to keep meaning exactly what it says.
    ///
    /// The capabilities are the ones the acting verbs need and no others:
    ///
    ///   * ``Capability/readSidebar`` — the browser-model reads still work. Acting is a superset of
    ///     ``readOnly``, not a replacement: opening a tab does not make reading the model unsafe.
    ///   * ``Capability/readPage`` — ``get_page_text`` reads page content and is one of the six verbs
    ///     this grant is minted for.
    ///   * ``Capability/actTabsOwn`` — the authority to change a tab *this session opened*, and no
    ///     other. The `(own)` scope is the safety property: an acting session still cannot touch the
    ///     tab the user is reading. The request does not carry a tab's provenance, so keeping a call to
    ///     the session's own tabs is the host's job when it resolves a target; this grant's part is
    ///     that the verb needs this capability at all, so a session cannot ask to act without it.
    ///   * ``Capability/actPage`` — the authority to **act on the page** inside a tab the session owns:
    ///     ``click`` and ``type_text``. It is in the default grant because it can only ever reach a tab
    ///     this session already owns, in the session's own profile — the boundary ``actTabsOwn`` draws —
    ///     so it adds no reach the grant did not already have; it widens *what* a session may do to its
    ///     own page, not *whose* pages it can reach. The verbs go through the engine's own input pipeline
    ///     so the page sees real input, and they have no undo entry because they change no browser state.
    ///   * ``Capability/askUser`` — the authority to **ask the person** (`ask_user`,
    ///     `request_permission`, `report_activity`). It is in the default grant because §8 makes
    ///     human-in-the-loop a first-class part of the surface, not something a session has to be
    ///     escalated into: an agent that cannot ask is an agent that cannot be supervised, and the
    ///     person is already the one who let it connect. It can change nothing on its own — a question
    ///     changes nothing, and a permission it asks for is the person's decision, not the capability's.
    ///     See ``Capability/askUser`` for why it is nonetheless classified as mutating.
    ///
    /// Deliberately **not** held, each because it is an authority the user has to grant on purpose and
    /// none is implied by "may act": ``Capability/navigateFile`` (a file navigation is L3's and is a
    /// separate thing to approve, not a side effect of acting on tabs), ``Capability/actProfile`` (the
    /// escalation that reaches the user's logged-in identity), ``Capability/executeScript`` and
    /// ``Capability/useSecret``.
    public static func acting(profileID: EngineProfileID, transport: Transport) -> SessionGrant {
        SessionGrant(
            capabilities: [.readSidebar, .readPage, .actTabsOwn, .actPage, .askUser],
            profileID: profileID,
            transport: transport
        )
    }

    /// Membership, and nothing else: no implication, no role, no wildcard. A capability is held or it
    /// is not, so `capabilities` can be shown to a user as the whole of what a session may do.
    public func permits(_ capability: Capability) -> Bool {
        capabilities.contains(capability)
    }

    /// The capabilities that let a session **change** something, as opposed to read it.
    ///
    /// Kept as one list so "is this session read-only?" is a fact a caller reads rather than a
    /// condition each surface invents. Every capability that is not a read lives here; a read is
    /// exactly ``Capability/readSidebar`` or ``Capability/readPage``, and the two are the complement
    /// of this set. A capability added later must be classified here on purpose — the alternative is
    /// that it defaults to "read", which is the dangerous direction to be wrong in.
    ///
    /// ``Capability/askUser`` is here although asking changes nothing *by itself*: an approval it
    /// records widens the session's grant, so a grant holding it is not read-only in the sense
    /// ``isReadOnly`` promises. Classifying it as a read would make that summary a lie, which is the
    /// exact failure ``isReadOnly`` was fixed for once already.
    public static let mutating: Set<Capability> = [
        .actTabsOwn, .actPage, .actProfile, .navigateFile, .executeScript, .askUser,
        .useSecret, .uploadFile,
    ]

    /// Whether this session can only read. True when it holds no ``mutating`` capability.
    ///
    /// `capabilities` reports this, and it is the one field a caller can use to decide how much to
    /// trust the surface. It was **stale while the surface could already act** — it hardcoded `true`
    /// and listed only the read tools even after the broker began minting an acting grant — which
    /// made the one honest summary a session could read into a lie (`capabilities`' own purpose).
    public var isReadOnly: Bool {
        capabilities.isDisjoint(with: Self.mutating)
    }
}

extension SessionGrant.Capability {
    /// Whether a person can be asked to add this capability because **a reachable call reads it**.
    ///
    /// This is what keeps `request_permission` from selling a promise. A capability earns a place in
    /// the requestable vocabulary only when holding it changes a decision: the seven that gate a tool
    /// or a call are requestable. ``SessionGrant/Capability/actProfile`` and
    /// ``SessionGrant/Capability/executeScript`` are **refusal labels**: the first names why a session
    /// cannot reach another profile (the binding is not purchasable), the second names the execution
    /// authority the surface does not offer when it refuses an unsafe scheme. Holding either changes
    /// nothing, so an approval for one would be theatre; both are refused at the boundary rather than
    /// silently accepted.
    ///
    /// `AGENT-SURFACE.md` §6: the grant admits **tools**. Reach — profile binding, the agent space,
    /// the tabs this session opened, a person's control — is a second layer that can only narrow what
    /// an admitted tool may touch. It is never for sale.
    public var isRequestable: Bool {
        switch self {
        case .actProfile, .executeScript: false
        case .readSidebar, .readPage, .actTabsOwn, .actPage, .askUser, .navigateFile,
             .useSecret, .uploadFile:
            true
        }
    }
}
