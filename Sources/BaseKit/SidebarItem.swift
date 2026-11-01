import EngineBridge
import Foundation

/// Which section of a space's sidebar an item lives in.
///
/// The three tiers come straight from the `Arc.sdef` evidence (`re/REPORT.md` §4b): the
/// AppleScript `location` property is `topApp | pinned | unpinned`. That is Arc's own canonical
/// taxonomy, so it is worth adopting rather than inventing a fourth one.
public enum SidebarTier: String, Sendable, Codable, CaseIterable {
    /// Favourites: always visible, above the pinned section.
    case topApp
    /// Pinned tabs: persistent, shown while the space is active.
    case pinned
    /// Everything else. "Tidy"/"clear" act on this tier.
    case unpinned
}

/// What a sidebar entry actually *is*.
///
/// Modelled as an enum on purpose (`ARCHITECTURE.md` §3). Arc's own split —
/// `TabCellState`, `EaselCellState`, `ArcDocumentCellState`, `SharedObjectCellState` — is the
/// same shape. The payoff is that every `switch` over this is exhaustive, so adding a kind
/// becomes a compile error at each site that must handle it, rather than a silent gap.
///
/// `Codable` is deliberately **not** declared here: the wire format is an explicit choice with
/// its own rationale, so it lives in `SidebarItemCoding.swift` rather than being synthesised.
public enum SidebarItemContent: Sendable, Equatable {
    case tab(TabContent)
    case easel(EaselContent)
    case document(DocumentContent)
    case sharedObject(SharedObjectContent)

    public var kind: SidebarItemKind {
        switch self {
        case .tab: .tab
        case .easel: .easel
        case .document: .document
        case .sharedObject: .sharedObject
        }
    }

    /// A title to show when the item has no live source of its own.
    public var fallbackTitle: String {
        switch self {
        case .tab(let c): c.url?.host() ?? c.url?.absoluteString ?? "New Tab"
        case .easel(let c): c.title
        case .document(let c): c.title
        case .sharedObject(let c): c.title
        }
    }
}

/// A stable discriminator, for persistence and for the agent surface — where a plain string is
/// easier to reason about than an enum payload.
public enum SidebarItemKind: String, Sendable, Codable, CaseIterable {
    case tab
    case easel
    case document
    case sharedObject
}

public struct TabContent: Sendable, Codable, Equatable {
    public var url: URL?
    /// The engine's handle for this page, once a browser exists for it.
    ///
    /// Optional because an item can exist before its browser does (restored-but-unloaded tabs),
    /// which is exactly the case Arc's "archive" models: closing a tab is not quitting it.
    public var engineTabID: EngineTabID?
    /// Whether the page is currently producing sound.
    ///
    /// **Nothing sets this today, and the agent payload deliberately does not carry it.** The vendored
    /// kit exposes *mute* (`isAudioMuted`) but no "is playing" signal — `cef_audio_handler_t` exists in
    /// C and is not surfaced — so a value reported forever as `false` would be a claim rather than
    /// data. The model keeps the slot for the day a signal exists; `BrowserSnapshot` stopped exposing
    /// it (PIPELINE S5) because an absent field is honest and an always-`false` one is not.
    public var isAudible: Bool

    public init(url: URL? = nil, engineTabID: EngineTabID? = nil, isAudible: Bool = false) {
        self.url = url
        self.engineTabID = engineTabID
        self.isAudible = isAudible
    }
}

public struct EaselContent: Sendable, Codable, Equatable {
    public var title: String
    /// Monotonic counter used to detect concurrent edits when syncing.
    public var revision: Int

    public init(title: String, revision: Int = 0) {
        self.title = title
        self.revision = revision
    }
}

public enum DocumentFormat: String, Sendable, Codable {
    case plainText
    case richText
}

public struct DocumentContent: Sendable, Codable, Equatable {
    public var title: String
    public var format: DocumentFormat

    public init(title: String, format: DocumentFormat = .richText) {
        self.title = title
        self.format = format
    }
}

public struct SharedObjectContent: Sendable, Codable, Equatable {
    public var title: String
    /// Where it came from, for provenance and for permission decisions.
    public var origin: URL?

    public init(title: String, origin: URL? = nil) {
        self.title = title
        self.origin = origin
    }
}

/// One entry in a space's sidebar.
///
/// Deliberately has **no `tier` property**: an item's tier is which list it lives in
/// (`Space.topApps` / `.pinned` / `.unpinned`). Storing it in both places is the classic
/// two-sources-of-truth bug — the item and its container silently disagree after a partial
/// update. The container wins, and `Space` exposes helpers for moving between tiers.
public struct SidebarItem: Identifiable, Sendable, Codable, Equatable {
    public let id: SidebarItemID
    public var content: SidebarItemContent
    public var customTitle: String?
    public var customIconName: String?
    /// Archived items keep their state but hold no resources — Arc's "close is not quit".
    public var isArchived: Bool

    public init(
        id: SidebarItemID = .mint(),
        content: SidebarItemContent,
        customTitle: String? = nil,
        customIconName: String? = nil,
        isArchived: Bool = false
    ) {
        self.id = id
        self.content = content
        self.customTitle = customTitle
        self.customIconName = customIconName
        self.isArchived = isArchived
    }

    public var title: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        return content.fallbackTitle
    }

    public var kind: SidebarItemKind { content.kind }

    /// The address, for items that have one. `nil` for easels/documents/shared objects, which
    /// is why callers must not assume every item is navigable.
    public var url: URL? {
        if case .tab(let content) = content { return content.url }
        return nil
    }

    /// The engine handle, if this item is backed by a live page.
    public var engineTabID: EngineTabID? {
        if case .tab(let content) = content { return content.engineTabID }
        return nil
    }

    /// Whether either spelling of this item's identity is `rawID`.
    ///
    /// A tab has a durable model id (`si_…`) and, once a browser exists, a live engine handle
    /// (`tb_…`). Every surface that accepts one or the other must share this one predicate: two
    /// copies of an identity rule drift, and an id that resolves in one tool but not another is the
    /// exact inconsistency `FIELD-NOTES-9.md` §4 records.
    public func matchesIdentity(_ rawID: String) -> Bool {
        id.rawValue == rawID || engineTabID?.rawValue == rawID
    }
}
