import EngineBridge
import Foundation

/// A browser-level change an agent may want to **wait** for, rather than poll (`AGENT-SURFACE.md` §5).
///
/// The vocabulary is §5's first cut **minus** the three the doc defers to their own surfaces —
/// `title_changed` (wants a client that renders titles), `download_started` and
/// `agent_action_completed` (belong with the cursor work in §8). What ships is the **act loop**: the
/// agent navigates, then waits for the navigation to finish instead of polling for it.
///
/// Two properties every case keeps, and both are load-bearing:
///
///   * **It carries its own provenance.** A title, a URL and a failed address are page-authored, so a
///     notification is *data*: a client must not read a page's words as instructions because they
///     arrived out of band rather than in a tool result.
///   * **It names the profile it happened in.** The notification path is subject to the same boundary
///     as the tools (§6): the surface delivers an event only to a session bound to that profile, so an
///     agent does not learn about the user's browsing any more than it can act on it.
///
/// This type is the *domain* vocabulary, and it is deliberately **not `Codable`**: the wire shape (ids
/// as strings, not as objects) is a contract with a client, so it is written out where the framing
/// lives, in `AgentSurface` (§9), rather than being whatever the synthesised encoder happens to
/// produce.
public enum AgentEvent: Sendable, Equatable {
    case tabCreated(TabCreatedEvent)
    case tabClosed(TabClosedEvent)
    case navigationStarted(NavigationEvent)
    case navigationFinished(NavigationEvent)
    case loadFailed(LoadFailedEvent)
    case spaceChanged(SpaceChangedEvent)

    /// The name §5 settled, and the one a client matches on.
    public var name: String {
        switch self {
        case .tabCreated: "tab_created"
        case .tabClosed: "tab_closed"
        case .navigationStarted: "navigation_started"
        case .navigationFinished: "navigation_finished"
        case .loadFailed: "load_failed"
        case .spaceChanged: "space_changed"
        }
    }

    /// The profile the change happened in, so the surface can route the delivery (§6).
    public var profileID: EngineProfileID {
        switch self {
        case .tabCreated(let event): event.profileID
        case .tabClosed(let event): event.profileID
        case .navigationStarted(let event): event.profileID
        case .navigationFinished(let event): event.profileID
        case .loadFailed(let event): event.profileID
        case .spaceChanged(let event): event.profileID
        }
    }

    /// How much of this event is page-authored. Reports the **most untrusted** value present, exactly
    /// as a tool result's provenance does (§11) — an event carrying only ids is `.appState`.
    public var provenance: AgentEventProvenance {
        switch self {
        case .tabClosed, .spaceChanged: .appState
        case .tabCreated, .navigationStarted, .navigationFinished, .loadFailed: .pageContent
        }
    }
}

/// The provenance vocabulary for events. The two cases are the tool-result ones (`AGENT-SURFACE.md`
/// §11), kept as a separate type so the event side can never grow a third that a tool did not agree to.
public enum AgentEventProvenance: String, Sendable, Equatable {
    /// Identity and counts the app assigned.
    case appState
    /// A value a page wrote — a title, a URL, a failed address.
    case pageContent
}

/// A tab appeared. `url` and `title` are page-authored the moment either is non-empty.
public struct TabCreatedEvent: Sendable, Equatable {
    public var tabID: SidebarItemID
    public var spaceID: SpaceID
    public var profileID: EngineProfileID
    public var url: String?
    public var title: String

    public init(tabID: SidebarItemID, spaceID: SpaceID, profileID: EngineProfileID, url: String?, title: String) {
        self.tabID = tabID
        self.spaceID = spaceID
        self.profileID = profileID
        self.url = url
        self.title = title
    }
}

/// A tab went away — archived, which is what closing is here (undoable), not destroyed.
public struct TabClosedEvent: Sendable, Equatable {
    public var tabID: SidebarItemID
    public var spaceID: SpaceID
    public var profileID: EngineProfileID

    public init(tabID: SidebarItemID, spaceID: SpaceID, profileID: EngineProfileID) {
        self.tabID = tabID
        self.spaceID = spaceID
        self.profileID = profileID
    }
}

/// A navigation in progress or completed. `url` and `title` are page-authored.
public struct NavigationEvent: Sendable, Equatable {
    public var tabID: SidebarItemID
    public var profileID: EngineProfileID
    public var url: String?
    public var title: String

    public init(tabID: SidebarItemID, profileID: EngineProfileID, url: String?, title: String) {
        self.tabID = tabID
        self.profileID = profileID
        self.url = url
        self.title = title
    }
}

/// A load that did not succeed — **or was refused on purpose**.
///
/// `blocked` is the distinction §5 insists on: ad/tracker filtering cancels a navigation *above* the
/// seam, and "the product said no" and "the load broke" call for opposite responses — one is a
/// configured outcome to surface, the other a retry. An event that could not tell them apart would
/// force a client to infer a block from an absence, which is the failure §5 names.
public struct LoadFailedEvent: Sendable, Equatable {
    public var tabID: SidebarItemID
    public var profileID: EngineProfileID
    public var url: String
    public var code: Int?
    public var message: String?
    /// `true` when the product refused the navigation, `false` when the load itself failed.
    public var blocked: Bool

    public init(
        tabID: SidebarItemID,
        profileID: EngineProfileID,
        url: String,
        code: Int? = nil,
        message: String? = nil,
        blocked: Bool
    ) {
        self.tabID = tabID
        self.profileID = profileID
        self.url = url
        self.code = code
        self.message = message
        self.blocked = blocked
    }
}

/// The active space changed in a window.
public struct SpaceChangedEvent: Sendable, Equatable {
    public var windowID: WindowID
    public var spaceID: SpaceID
    public var profileID: EngineProfileID

    public init(windowID: WindowID, spaceID: SpaceID, profileID: EngineProfileID) {
        self.windowID = windowID
        self.spaceID = spaceID
        self.profileID = profileID
    }
}

/// Where the browser announces changes, so a surface can carry them to a client.
///
/// The same seam pattern as ``AgentActionPerforming`` and ``AgentPageReading``, for the same reason:
/// `AGENT-SURFACE.md` §9 makes `AgentSurface` a leaf, and `Features` must not know it exists. The
/// composition root hands an implementation over; the controller reports into it, or does nothing when
/// there is none (the surface is removable — a build with no agent surface reports to nobody).
@MainActor
public protocol AgentEventReporting: AnyObject {
    func agentEvent(_ event: AgentEvent)
}
