import EngineBridge
import Foundation

/// A snapshot of another page explicitly attached to a page's chat.
///
/// This is **not** what the agent happened to read. It is a person-approved share, carries the
/// document generation it came from, and is invalidated by navigation rather than silently refreshed.
public struct SharedPageContext: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(sourceTabID.rawValue):\(documentVersion)" }
    public var sourceTabID: SidebarItemID
    public var documentVersion: UInt64
    public var url: String
    public var text: String
    public var sharedAt: Date
    public var isPrivate: Bool
    /// The shared page navigated after this snapshot was taken. The text is kept as historical
    /// evidence and shown as stale; it is never presented as the page's current content.
    public var isStale: Bool

    public init(
        sourceTabID: SidebarItemID,
        documentVersion: UInt64,
        url: String,
        text: String,
        sharedAt: Date = Date(),
        isPrivate: Bool = false,
        isStale: Bool = false
    ) {
        self.sourceTabID = sourceTabID
        self.documentVersion = documentVersion
        self.url = url
        self.text = text
        self.sharedAt = sharedAt
        self.isPrivate = isPrivate
        self.isStale = isStale
    }

    private enum CodingKeys: String, CodingKey {
        case sourceTabID, documentVersion, url, text, sharedAt, isPrivate, isStale
    }

    /// Decoded by hand so a share written before the stale flag existed still reads as a live
    /// snapshot rather than failing the whole archive.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sourceTabID = try values.decode(SidebarItemID.self, forKey: .sourceTabID)
        documentVersion = try values.decode(UInt64.self, forKey: .documentVersion)
        url = try values.decode(String.self, forKey: .url)
        text = try values.decode(String.self, forKey: .text)
        sharedAt = try values.decode(Date.self, forKey: .sharedAt)
        isPrivate = try values.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        isStale = try values.decodeIfPresent(Bool.self, forKey: .isStale) ?? false
    }

    /// Whether this snapshot still describes the context `current` names.
    ///
    /// Both halves matter. A load moves `documentVersion`; a same-document navigation (`pushState`,
    /// an SPA route) moves only `url`. Comparing the generation alone is what let a snapshot of
    /// `/a` stay "current" after the page's address became `/b`.
    ///
    /// A snapshot of an unaddressed tab stores `""`; `current.url` is `nil` in the same case, so the
    /// comparison normalises rather than calling the two contexts different.
    public func matches(_ current: PageContextIdentity) -> Bool {
        documentVersion == current.documentVersion && url == (current.url ?? "")
    }
}

/// One durable chat per page.
///
/// The page session is the conversation identity; a transport session (`as_…`) is only a connection
/// that may serve it. That separation is what lets a one-shot `crab exec` open a tab, and a later
/// command read it without the tab being reclaimed on disconnect.
public struct PageSession: Identifiable, Codable, Sendable, Equatable {
    public let id: PageSessionID
    public var tabID: SidebarItemID
    public var profileID: EngineProfileID
    /// The conversation record this page's chat is saved as. Empty until a first turn is created.
    public var conversationID: String
    public var sharedContexts: [SharedPageContext]
    /// Transport sessions currently serving this page. Runtime-only; cleared on save/load.
    public var attachedSessionIDs: [String]
    public var lastActiveAt: Date
    public var isPrivate: Bool

    public init(
        id: PageSessionID = .mint(),
        tabID: SidebarItemID,
        profileID: EngineProfileID,
        conversationID: String = "",
        sharedContexts: [SharedPageContext] = [],
        attachedSessionIDs: [String] = [],
        lastActiveAt: Date = Date(),
        isPrivate: Bool = false
    ) {
        self.id = id
        self.tabID = tabID
        self.profileID = profileID
        self.conversationID = conversationID
        self.sharedContexts = sharedContexts
        self.attachedSessionIDs = attachedSessionIDs
        self.lastActiveAt = lastActiveAt
        self.isPrivate = isPrivate
    }

    public var isAttached: Bool { !attachedSessionIDs.isEmpty }
}

public enum PageSessionStoreError: Error, Equatable, CustomStringConvertible {
    case unsupportedVersion(Int), corrupt, writeFailed, tooLarge

    public var description: String {
        switch self {
        case .unsupportedVersion(let version): "Page sessions use unsupported version \(version)."
        case .corrupt: "Page sessions could not be read safely."
        case .writeFailed: "Page sessions could not be written."
        case .tooLarge: "Page sessions exceed the archive limit."
        }
    }
}

/// The persisted page-session document. Private sessions never reach it.
public struct PageSessionArchive: Codable, Sendable, Equatable {
    public static let schemaVersion = 1
    public static let maximumSessions = 100
    public static let maximumEncodedBytes = 4 * 1024 * 1024
    public var sessions: [PageSession]

    public init(sessions: [PageSession] = []) { self.sessions = sessions }

    /// The persisted form: private sessions and private shared contexts are dropped, live transport
    /// attachments are cleared, and no context outlives the document generation it came from.
    public func publicSnapshot() throws -> Self {
        let visible = sessions.filter { !$0.isPrivate }.map { session -> PageSession in
            var session = session
            session.attachedSessionIDs = []
            session.sharedContexts = session.sharedContexts.filter { !$0.isPrivate }
            return session
        }
        let result = Self(sessions: visible)
        try result.validate()
        return result
    }

    public func validate() throws {
        guard sessions.count <= Self.maximumSessions else { throw PageSessionStoreError.tooLarge }
        guard Set(sessions.map(\.id)).count == sessions.count else { throw PageSessionStoreError.corrupt }
        guard Set(sessions.map(\.tabID)).count == sessions.count else {
            throw PageSessionStoreError.corrupt
        }
        for session in sessions {
            guard !session.isPrivate,
                  session.tabID.rawValue.utf8.count <= 512,
                  session.conversationID.utf8.count <= 512,
                  session.sharedContexts.count <= 20,
                  session.sharedContexts.allSatisfy({
                      !$0.isPrivate && $0.text.utf8.count <= 8_192 && $0.url.utf8.count <= 8_192
                  }) else { throw PageSessionStoreError.corrupt }
        }
    }

    /// Re-points each session at this launch's profile id. Profile ids are minted per launch and the
    /// archive persists them, so without this a loaded session names a profile that does not exist
    /// and its chat resolves to nothing. Returns how many sessions changed.
    @discardableResult
    public mutating func remapProfiles(_ mapping: [EngineProfileID: EngineProfileID]) -> Int {
        guard !mapping.isEmpty else { return 0 }
        var changed = 0
        for index in sessions.indices {
            guard let fresh = mapping[sessions[index].profileID] else { continue }
            sessions[index].profileID = fresh
            changed += 1
        }
        return changed
    }
}

/// Reads and writes the page-session document. A missing file is an empty archive; a corrupt or
/// future file is refused rather than overwritten.
///
/// **Ownership:** this is a whole-file store. It must be written through the one
/// `SharedPageSessions` value every window uses, never from a per-window copy — a copy that missed a
/// row another window wrote would delete it on the next save.
public struct PageSessionStore: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() throws -> PageSessionArchive {
        guard FileManager.default.fileExists(atPath: url.path) else { return PageSessionArchive() }
        guard let data = try? Data(contentsOf: url) else { throw PageSessionStoreError.corrupt }
        guard data.count <= PageSessionArchive.maximumEncodedBytes else { throw PageSessionStoreError.corrupt }
        struct Probe: Decodable { var schemaVersion: Int }
        guard let version = try? JSONDecoder().decode(Probe.self, from: data).schemaVersion else {
            throw PageSessionStoreError.corrupt
        }
        guard version == PageSessionArchive.schemaVersion else {
            throw PageSessionStoreError.unsupportedVersion(version)
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let archive = try decoder.decode(StoreEnvelope<PageSessionArchive>.self, from: data).document
            return try archive.publicSnapshot()
        } catch {
            throw PageSessionStoreError.corrupt
        }
    }

    public func save(_ archive: PageSessionArchive) throws {
        // A valid in-memory snapshot never gives permission to overwrite an unreadable disk file.
        if FileManager.default.fileExists(atPath: url.path) { _ = try load() }
        let snapshot = try archive.publicSnapshot()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(StoreEnvelope(schemaVersion: PageSessionArchive.schemaVersion, document: snapshot))
        guard data.count <= PageSessionArchive.maximumEncodedBytes else { throw PageSessionStoreError.tooLarge }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw PageSessionStoreError.writeFailed
        }
    }
}

public enum PageSessionRoutingError: Error, Equatable, CustomStringConvertible {
    case unknownPageSession(PageSessionID)
    case unknownTab(SidebarItemID)
    case tabMismatch(expected: SidebarItemID, actual: SidebarItemID)
    case foreignTransport
    case privateContext

    public var description: String {
        switch self {
        case .unknownPageSession(let id): "No page session with id \(id)."
        case .unknownTab(let id): "No page session for tab \(id)."
        case .tabMismatch(let expected, let actual):
            "This turn belongs to tab \(actual), but the page session is for \(expected)."
        case .foreignTransport: "This transport is not attached to that page session."
        case .privateContext: "A private page cannot be shared into a page session."
        }
    }
}

/// The routing table that keeps one page's chat separate from another's.
///
/// It is deliberately pure and independent of the socket and UI: a transport attaches to a page
/// session, a turn routes only when its tab matches that session, and sharing is explicit. That is
/// what H2's per-page panel and H3's agent routing can both build on without re-deciding the rules.
public struct PageSessionRouter: Sendable, Equatable {
    public private(set) var sessions: [PageSession]
    private var transportPages: [String: PageSessionID]

    public init(sessions: [PageSession] = [], transportPages: [String: PageSessionID] = [:]) {
        self.sessions = sessions
        self.transportPages = transportPages
    }

    public func session(forTab tabID: SidebarItemID) -> PageSession? {
        sessions.first { $0.tabID == tabID }
    }

    public func session(forConversation conversationID: String) -> PageSession? {
        guard !conversationID.isEmpty else { return nil }
        return sessions.first { $0.conversationID == conversationID }
    }

    public func pageSession(forTransport transportID: String) -> PageSession? {
        guard let id = transportPages[transportID] else { return nil }
        return sessions.first { $0.id == id }
    }

    public func canRead(_ pageSessionID: PageSessionID, transportID: String) -> Bool {
        transportPages[transportID] == pageSessionID
    }

    @discardableResult
    public mutating func upsert(_ session: PageSession) -> PageSessionID {
        if let index = sessions.firstIndex(where: { $0.id == session.id || $0.tabID == session.tabID }) {
            sessions[index] = session
        } else {
            sessions.append(session)
        }
        return session.id
    }

    /// Attaches a transport to one page session. A transport serves one page at a time by default;
    /// attaching it elsewhere detaches it from the old page.
    public mutating func attach(transportID: String, to pageSessionID: PageSessionID) throws {
        guard let index = sessions.firstIndex(where: { $0.id == pageSessionID }) else {
            throw PageSessionRoutingError.unknownPageSession(pageSessionID)
        }
        if let previous = transportPages[transportID],
           let previousIndex = sessions.firstIndex(where: { $0.id == previous }) {
            sessions[previousIndex].attachedSessionIDs.removeAll { $0 == transportID }
        }
        transportPages[transportID] = pageSessionID
        if !sessions[index].attachedSessionIDs.contains(transportID) {
            sessions[index].attachedSessionIDs.append(transportID)
        }
    }

    public mutating func detach(transportID: String) {
        guard let id = transportPages.removeValue(forKey: transportID),
              let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].attachedSessionIDs.removeAll { $0 == transportID }
    }

    /// Routes a turn only to the page session whose tab it belongs to. The transport must already
    /// be attached; a turn for another page is refused rather than delivered to the wrong chat.
    public func route(_ turn: PersonTurn, to pageSessionID: PageSessionID, transportID: String) throws {
        guard let session = sessions.first(where: { $0.id == pageSessionID }) else {
            throw PageSessionRoutingError.unknownPageSession(pageSessionID)
        }
        guard canRead(pageSessionID, transportID: transportID) else {
            throw PageSessionRoutingError.foreignTransport
        }
        guard turn.context.tabID == session.tabID else {
            throw PageSessionRoutingError.tabMismatch(expected: session.tabID, actual: turn.context.tabID)
        }
    }

    /// Explicitly shares another page's snapshot into a page session. Private pages are refused.
    public mutating func share(_ context: SharedPageContext, into pageSessionID: PageSessionID) throws {
        guard !context.isPrivate else { throw PageSessionRoutingError.privateContext }
        guard let index = sessions.firstIndex(where: { $0.id == pageSessionID }) else {
            throw PageSessionRoutingError.unknownPageSession(pageSessionID)
        }
        sessions[index].sharedContexts.removeAll { $0.sourceTabID == context.sourceTabID }
        sessions[index].sharedContexts.append(context)
    }

    /// A navigation marks every snapshot of that tab stale. The chat and the evidence survive; the
    /// evidence is never presented as the new document.
    public mutating func invalidateSharedContexts(forTab tabID: SidebarItemID, current: PageContextIdentity) {
        for index in sessions.indices {
            for sharedIndex in sessions[index].sharedContexts.indices
            where sessions[index].sharedContexts[sharedIndex].sourceTabID == tabID
                && !sessions[index].sharedContexts[sharedIndex].matches(current) {
                sessions[index].sharedContexts[sharedIndex].isStale = true
            }
        }
    }

    /// Removes one page's snapshot from one chat. The person's explicit removal, distinct from a
    /// navigation making it stale.
    public mutating func removeSharedContext(sourceTabID: SidebarItemID, from pageSessionID: PageSessionID) {
        guard let index = sessions.firstIndex(where: { $0.id == pageSessionID }) else { return }
        sessions[index].sharedContexts.removeAll { $0.sourceTabID == sourceTabID }
    }

    /// Drops the least-recently-active persistable sessions until at most `maximum` remain.
    ///
    /// This is **eviction, not close-cleanup**: a page session outlives its tab on purpose — the
    /// "All chats" view is meant to reach a chat whose page is closed (`.plan/page-sessions.md:74`) —
    /// so the archive bound is the one thing that removes one. Without it the 101st session made
    /// every later save throw, and page-chat persistence stopped silently for the rest of the
    /// launch.
    ///
    /// A session with an attached transport is a chat someone may be typing into, so it is dropped
    /// only when no unattached session is left. `keeping` is for the chat the person is looking at,
    /// which must not disappear from under them.
    ///
    /// Every dropped id is removed from `transportPages` as well: the routing map must never name a
    /// session that no longer exists.
    @discardableResult
    public mutating func trimToMaximum(
        _ maximum: Int, keeping: PageSessionID? = nil
    ) -> [PageSessionID] {
        let persistable = sessions.filter { !$0.isPrivate }
        guard persistable.count > maximum else { return [] }
        let candidates = persistable
            .filter { $0.id != keeping }
            .sorted { a, b in
                if a.isAttached != b.isAttached { return !a.isAttached }
                if a.lastActiveAt != b.lastActiveAt { return a.lastActiveAt < b.lastActiveAt }
                return a.id.rawValue < b.id.rawValue
            }
        let dropped = candidates.prefix(persistable.count - maximum)
        guard !dropped.isEmpty else { return [] }
        let ids = Set(dropped.map(\.id))
        sessions.removeAll { ids.contains($0.id) }
        transportPages = transportPages.filter { !ids.contains($0.value) }
        return dropped.map(\.id)
    }
}

/// What an agent transport is currently serving.
///
/// A transport (`as_…`) attaches to one page session (`ps_…`) at a time. The summary is what
/// `select_page_session` returns, so an agent can see which page its subsequent person-turn reads
/// belong to without guessing from the last tab it touched.
public struct AgentPageSessionSummary: Codable, Sendable, Equatable {
    public var pageSessionID: PageSessionID
    public var tabID: SidebarItemID
    public var profileID: EngineProfileID
    public var url: String
    public var title: String
    public var isPrivate: Bool
    public var sharedContextCount: Int

    public init(
        pageSessionID: PageSessionID,
        tabID: SidebarItemID,
        profileID: EngineProfileID,
        url: String,
        title: String,
        isPrivate: Bool = false,
        sharedContextCount: Int = 0
    ) {
        self.pageSessionID = pageSessionID
        self.tabID = tabID
        self.profileID = profileID
        self.url = url
        self.title = title
        self.isPrivate = isPrivate
        self.sharedContextCount = sharedContextCount
    }

    enum CodingKeys: String, CodingKey {
        case url, title
        case pageSessionID = "page_session_id"
        case tabID = "tab_id"
        case profileID = "profile_id"
        case isPrivate = "is_private"
        case sharedContextCount = "shared_context_count"
    }

    /// Ids are strings on the wire, like every other id in this surface. The synthesized encoding
    /// would nest them as `{"rawValue": …}`, which an agent cannot feed back into
    /// `select_page_session` without guessing at the shape.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        pageSessionID = PageSessionID(rawValue: try values.decode(String.self, forKey: .pageSessionID))
        tabID = SidebarItemID(rawValue: try values.decode(String.self, forKey: .tabID))
        profileID = EngineProfileID(rawValue: try values.decode(String.self, forKey: .profileID))
        url = try values.decode(String.self, forKey: .url)
        title = try values.decode(String.self, forKey: .title)
        isPrivate = try values.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        sharedContextCount = try values.decodeIfPresent(Int.self, forKey: .sharedContextCount) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(pageSessionID.rawValue, forKey: .pageSessionID)
        try values.encode(tabID.rawValue, forKey: .tabID)
        try values.encode(profileID.rawValue, forKey: .profileID)
        try values.encode(url, forKey: .url)
        try values.encode(title, forKey: .title)
        try values.encode(isPrivate, forKey: .isPrivate)
        try values.encode(sharedContextCount, forKey: .sharedContextCount)
    }
}

public enum AgentPageSessionError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The transport has not called `select_page_session`, so a page-scoped call has no thread.
    case noPageSession
    case unknownPageSession(PageSessionID)
    case unknownTab(SidebarItemID)
    case unknownIdentifier(String)
    case privatePage(SidebarItemID)
    case foreignTab(SidebarItemID)
    case notAttached(PageSessionID)

    public var description: String {
        switch self {
        case .noPageSession:
            "No page session is selected. Call select_page_session with a tab_id or page_session_id first."
        case .unknownPageSession(let id):
            "No page session with id \(id)."
        case .unknownTab(let id):
            "No tab with id \(id), or it has no page session."
        case .unknownIdentifier(let raw):
            "Expected a page_session_id (ps_…), tab_id (si_… or tb_…) or an addressed turn_id (pt_…), not \(raw)."
        case .privatePage(let id):
            "Tab \(id) is private. Only an explicitly sent request can select its captured conversation."
        case .foreignTab(let id):
            "Tab \(id) is not in this session's space and has not been shared with it."
        case .notAttached(let id):
            "This transport is not attached to page session \(id)."
        }
    }
}

/// The seam the agent surface uses to bind a transport to one page's chat.
///
/// It is separate from `AgentPersonTurnHandling` because the two answer different questions: the
/// router says *which page*, the handler says *what is in its thread*. Keeping them apart is what
/// lets a transport move between pages without either one re-deciding the other's rules.
@MainActor
public protocol AgentPageSessionRouting: AnyObject {
    /// Attaches this transport by a page/tab identifier, or an explicitly addressed `pt_…` request.
    func agentSelectPageSession(sessionID: String, identifier: String) throws -> AgentPageSessionSummary
    /// The page this transport currently serves, or `nil` when it has not selected one.
    func agentCurrentPageSession(sessionID: String) -> AgentPageSessionSummary?
    /// The page this transport must serve, or a typed `noPageSession` refusal.
    func agentRequirePageSession(sessionID: String) throws -> AgentPageSessionSummary
}

/// A person's explicit act on a page's shared context, recorded for the audit log.
///
/// The audit stores this action and the two ids, never the page text: the text is page-authored
/// and an audit log is the wrong place to accumulate it.
public enum PageContextAuditAction: String, Sendable, Equatable {
    case share
    case remove
    case invalidate
}
