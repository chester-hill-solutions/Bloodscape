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
        /// Act on any tab, the user's included.
        case actTabsAny = "act:tabs(any)"
        case actSpaces = "act:spaces"
        /// Change which profile a session is using. This is the escalation that can reach the user's
        /// logged-in identity, which is why it is granted per session and never by default (§6,
        /// locked decision 4).
        case actProfile = "act:profile"
        case navigateFile = "navigate:file"
        case executeScript = "execute:javascript"
        case download = "download"
        case netLocal = "net:local"
    }

    public enum Transport: String, Codable, Sendable { case stdio, http }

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

    /// Membership, and nothing else: no implication, no role, no wildcard. A capability is held or it
    /// is not, so `capabilities` can be shown to a user as the whole of what a session may do.
    public func permits(_ capability: Capability) -> Bool {
        capabilities.contains(capability)
    }
}
