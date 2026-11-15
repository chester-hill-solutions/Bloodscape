import BaseKit
import EngineBridge
import Foundation

/// The pure projection from the model to tool payloads.
///
/// It lives in `AgentSurface`, not `BaseKit`, because the model is the input and the tool payload is
/// the output — an agent concern does not belong in the domain module. It takes a `Workspace`, a
/// `HistoryStore` or a `DownloadStore` and returns JSON. There is no controller, no engine, no I/O
/// and no AppKit here, and that purity is the whole reason a read tool can be trusted to report the
/// **model** rather than a rendered approximation of it: nothing in this file can round a title
/// through a view, drop a tab because it scrolled out of the sidebar, or invent a window the model
/// does not have.
///
/// ## Provenance (`AGENT-SURFACE.md` §11.2, locked decision D3)
///
/// Every payload states the *most* untrusted provenance it contains, because a caller cannot be
/// expected to re-derive which fields were page-derived from the JSON alone. Two facts drive the
/// choices below:
///
///   * The model stores **one** title per item and no flag saying whether a page or a person wrote
///     it. Rather than guess, a title is always treated as page-authored. Over-labelling is safe;
///     under-labelling is not.
///   * A URL, a favicon URL and a download's file name all originate outside the app, so they are
///     page-authored even when they arrive via the model or the disk.
///
/// Concretely: `list_windows`, `list_tabs`, `get_tab`, `get_active_context`, `search_history` and
/// `list_downloads` report `.pageContent`; `list_spaces`, `list_profiles` and `capabilities` report
/// `.appState`. Each function's note repeats the reason where it is not obvious.
///
/// The split's structure — the space's `arrangement` and each pane's `share` — is **browser state**
/// and rides in those payloads without changing their label: a proportion and a slot id are ours,
/// not values a page can write, so `list_windows`' `pageContent` claim is still decided by its active
/// tab's title alone. See ``PaneSharePayload`` for where the distinction is kept.

// MARK: The change envelope (FND-2 — DEC-9, DEC-18, DEC-B13)

/// What a page-acting call **did**, as distinct from what it was asked to do — the three facts a
/// caller needs before it decides to look again, and the reason none of them may be collapsed
/// into the others (DEC-B13).
///
/// `delivered` says the input reached the engine; a call that returns at all was dispatched, so
/// `false` here is reserved for a future slice that can observe partial delivery, and today it
/// travels as `true` on every result that carries an outcome. `changed` says state moved *as
/// far as this call observed* — `false` with `verified: "none"` means "nothing was observed",
/// never "nothing happened". `verified` names the strongest evidence obtained, and `evidence`
/// is our own one-line account of where that evidence came from: it never quotes page text,
/// for the same reason `note` never does.
///
/// Read tools leave the whole outcome absent: they deliver no input, so every field would be a
/// vacuous claim dressed as an observation.
public struct ToolCallOutcome: Codable, Sendable, Equatable {
    /// The strongest evidence a call obtained about its own effect (DEC-B13). A **level**, never
    /// a boolean: "did anything verify?" is not a question with a yes/no answer a caller can act
    /// on, because "the DOM moved" and "the address changed" license different next steps.
    public enum Verification: String, Codable, Sendable, CaseIterable {
        /// No evidence was obtained — either none was requested (`diff: "none"`), the reads did
        /// not answer, or the reads answered and nothing moved. The `evidence` line says which.
        case none
        /// A fingerprint read was taken **and the page moved** — elements appeared or vanished,
        /// or the mutation generation advanced. The weakest *positive* verification there is,
        /// and the only kind this slice claims.
        case dom
        /// Reserved for a slice that can observe the server's own record of the action. Never
        /// emitted today: claiming server confirmation without asking the server would be the
        /// exact "advertised contract the implementation ignores" this surface refuses to ship.
        case server
        /// The tab's recorded address changed — the browser itself navigated, which is stronger
        /// than any in-page observation because it is a commit, not a DOM snapshot.
        case navigation
    }

    public var delivered: Bool
    public var changed: Bool
    public var verified: Verification
    /// Our one-line account of the strongest evidence, in our words. Never page text.
    public var evidence: String

    public init(delivered: Bool, changed: Bool, verified: Verification, evidence: String) {
        self.delivered = delivered
        self.changed = changed
        self.verified = verified
        self.evidence = evidence
    }
}

/// The bounded before/after diff of what one page-acting call moved (DEC-9, WS-K). Every field
/// answers one question a caller would otherwise need a whole extra read for:
///
///   * `url_changed` / `title_changed` — did the *browser's own record* of the tab move? These
///     come from the model, not the page, which is why they can be answered without a page read
///     even when `diff` is `"none"`. (They are still about page-authored values — the address is
///     wherever the page navigated to — which is one reason a result carrying a `change` is
///     `provenance: .pageContent` however its own payload is labelled.)
///   * `document_changed` — did the page's **mutation generation** move (DEC-21)? This is the
///     SPA re-render signal `documentVersion` cannot give (it moves only on the navigation-start
///     edge). A known limit, stated here rather than discovered: the generation is per-document,
///     so it is compared for *inequality*; a navigation to an equally-quiet document can leave
///     it unchanged, and `url_changed` is the signal that catches that case.
///   * `added` / `removed` — which addressable elements appeared and vanished, **with handles**,
///     so a `run` step can act on what a click opened without a second read (the WS-J pairing).
///     Entries are keyed by `role + name + ordinal`, never by handle — handles are stable only
///     while the DOM is, so a re-render that mints new handles for the same elements is a
///     `document_changed`, not forty spurious add/remove pairs.
///   * `counts` — the **true** totals, so a capped list is a known prefix.
///   * `truncated` — whether any cap cut the lists. Exactly 20 added is *not* truncation; 21 is.
///   * `settled_ms` — how long the after-side waited for the page to stop moving before the
///     diff was taken. A bounded, reported wait — never a bare sleep.
public struct PageChange: Codable, Sendable, Equatable {
    /// One element that appeared (`added`) or vanished (`removed`).
    ///
    /// `handle` is the element's `eh_*` handle **from the read the entry came from** — for
    /// `added` that is the after-read, so it is fresh and immediately actionable; for `removed`
    /// it is the before-read's, which names what went away and is by definition no longer
    /// addressable. `name` is the element's whitespace-collapsed text capped at 120 characters:
    /// page-authored, which is what makes a carrying result `.pageContent`.
    public struct Entry: Codable, Sendable, Equatable {
        public var role: String
        public var name: String
        public var handle: String

        public init(role: String, name: String, handle: String) {
            self.role = role
            self.name = name
            self.handle = handle
        }
    }

    /// The true totals, reported beside the capped lists so a short list reads as a prefix.
    public struct Counts: Codable, Sendable, Equatable {
        public var added: Int
        public var removed: Int

        public init(added: Int, removed: Int) {
            self.added = added
            self.removed = removed
        }
    }

    public var urlChanged: Bool
    public var titleChanged: Bool
    public var documentChanged: Bool
    public var added: [Entry]
    public var removed: [Entry]
    public var counts: Counts
    public var truncated: Bool
    public var settledMs: Int

    public init(
        urlChanged: Bool,
        titleChanged: Bool,
        documentChanged: Bool,
        added: [Entry],
        removed: [Entry],
        counts: Counts,
        truncated: Bool,
        settledMs: Int
    ) {
        self.urlChanged = urlChanged
        self.titleChanged = titleChanged
        self.documentChanged = documentChanged
        self.added = added
        self.removed = removed
        self.counts = counts
        self.truncated = truncated
        self.settledMs = settledMs
    }

    enum CodingKeys: String, CodingKey {
        case added, removed, counts, truncated
        case urlChanged = "url_changed"
        case titleChanged = "title_changed"
        case documentChanged = "document_changed"
        case settledMs = "settled_ms"
    }
}


public enum BrowserSnapshot {

    // MARK: Windows

    /// Every window, with the label of the entry it is currently showing.
    ///
    /// Reported as `.pageContent` because a window's label is its active tab's title, and a title is
    /// page-authored. The window's own identity, mode and counts are trusted, but a payload that
    /// mixes trusted and untrusted fields is only as trustworthy as its worst field.
    public static func windows(_ workspace: Workspace, as profile: EngineProfileID,
                               expandedPaneID: PaneID? = nil) -> ToolResult {
        let payload = WindowsPayload(
            windows: workspace.windows.map { windowPayload($0, as: profile, expandedPaneID: expandedPaneID) },
            count: workspace.windows.count
        )
        // The label is page-authored, so the result is page content **when a label was projected at
        // all** — checked against a *non-empty* title, so an empty one does not over-claim. When no
        // window in this session's profile has a label, the payload is pure browser state and says so:
        // provenance is a claim about the worst field actually present (`SECURITY-REVIEW.md` SR-7).
        let projectedALabel = workspace.windows.contains {
            $0.activeSpace?.profileID == profile && $0.activeItem?.title.isEmpty == false
        }
        return ToolResult(
            tool: "list_windows",
            provenance: projectedALabel ? .pageContent : .appState,
            data: encode(payload),
            note: "Window identity, mode and counts; `title` is the active entry's label when that entry is in this session's profile, and empty otherwise. `pane_layout` describes configured groups and ratios; `expanded_pane_id`, when present, temporarily fills the viewport. `arrangement` is the root axis and pane `share` is a legacy weight. All layout fields are browser state."
        )
    }

    // MARK: Spaces

    /// Spaces, optionally limited to one window.
    ///
    /// Reported as `.appState`: a space carries only identity, a user-chosen title, its profile, its
    /// order and its tab counts. No URL or page title is projected here, so nothing a page can write
    /// reaches the payload. A `windowID` that names no window yields an empty list rather than an
    /// error — the caller already rejects an unknown window before calling.
    public static func spaces(_ workspace: Workspace, windowID: WindowID?, expandedPaneID: PaneID? = nil) -> ToolResult {
        let windows = windowID.map { id in workspace.windows.filter { $0.id == id } } ?? workspace.windows
        var spaces: [SpacePayload] = []
        for window in windows {
            for space in window.spaces {
                spaces.append(spacePayload(space, in: window, expandedPaneID: expandedPaneID))
            }
        }
        let payload = SpacesPayload(spaces: spaces, count: spaces.count)
        return ToolResult(
            tool: "list_spaces",
            provenance: .appState,
            data: encode(payload),
            note: "Space identity, title, profile, tab counts and configured `pane_layout` groups/ratios — all browser state. `expanded_pane_id` temporarily fills the viewport without replacing that layout. `arrangement` is the root axis; pane `share` remains a legacy weight."
        )
    }

    // MARK: Tabs

    /// Sidebar entries, optionally filtered by space, tier and profile.
    ///
    /// The filters combine with AND, and every one of them is optional so a nil filter means "do not
    /// narrow on this axis". `pinned == true` selects the `.pinned` tier only; `pinned == false`
    /// selects the other two tiers (favourites and unpinned). A profile filter matches the space's
    /// profile, because a profile belongs to a space, not to an item.
    ///
    /// Reported as `.pageContent`: entries carry titles, URLs and (when a page has offered one) a
    /// link to its icon, all of which the page authored. Entries of every kind are returned — an
    /// easel or a document has no URL, and silently omitting it would make the surface lie about the
    /// user's sidebar — so each entry also carries its `kind`.
    public static func tabs(
        _ workspace: Workspace,
        spaceID: SpaceID?,
        pinned: Bool?,
        profileID: EngineProfileID?,
        authorities: [String: TabAuthoritySnapshot] = [:]
    ) -> ToolResult {
        var entries: [ItemPayload] = []
        for window in workspace.windows {
            for space in window.spaces {
                if let spaceID, space.id != spaceID { continue }
                if let profileID, space.profileID != profileID { continue }
                for tier in SidebarTier.allCases {
                    if let pinned, (tier == .pinned) != pinned { continue }
                    for item in space.items(in: tier) {
                        entries.append(itemPayload(item, tier: tier, window: window, space: space,
                                                   authority: authorities[item.id.rawValue]))
                    }
                }
            }
        }
        let payload = TabsPayload(tabs: entries, count: entries.count)
        return ToolResult(
            tool: "list_tabs",
            provenance: .pageContent,
            data: encode(payload),
            note: "Titles, URLs and icon links are page-authored; tier, order and ids are browser state."
        )
    }

    /// One sidebar entry by id, or `nil` when no such entry exists.
    ///
    /// Accepts either identity an id may carry: the entry's own `SidebarItemID` (`si_`) or, for an
    /// entry backed by a live page, its engine `EngineTabID` (`tb_`). Both are stable and both are
    /// given out by ``tabs(_:spaceID:pinned:profileID:)``, so a caller that echoes an id back must
    /// resolve whichever one it received. `nil` is the not-found signal; the caller turns it into a
    /// typed tool error rather than a panic. Archived entries are not exposed by M4.
    /// `live` is the engine's own half of the answer, when the tab has a browser.
    public static func tab(_ workspace: Workspace, itemID: SidebarItemID,
                           live: AgentTabObservation? = nil,
                           authorities: [String: TabAuthoritySnapshot] = [:]) -> ToolResult? {
        for window in workspace.windows {
            for space in window.spaces {
                for tier in SidebarTier.allCases {
                    for item in space.items(in: tier) where matches(item, itemID) {
                        let payload = TabEnvelope(
                            tab: itemPayload(item, tier: tier, window: window, space: space,
                                             authority: authorities[item.id.rawValue]),
                            live: live.map(LiveTabPayload.init)
                        )
                        return ToolResult(
                            tool: "get_tab",
                            provenance: .pageContent,
                            data: encode(payload),
                            note: live?.lastPageReadTimedOutAt == nil
                                ? "One sidebar entry by stable id, plus live engine state when the tab has a browser; title and URL are page-authored."
                                : "One sidebar entry by stable id. `live.last_page_read_timed_out_at` is set: the renderer stopped answering page reads even though loading may report complete. Re-read with a fresh tab if it persists. Title and URL are page-authored."
                        )
                    }
                }
            }
        }
        return nil
    }

    // MARK: Active context

    /// What one window is showing right now: its active space, its active pane, and the entry that
    /// pane displays.
    ///
    /// Reported as `.pageContent` because a tab's title and URL ride along. `found` distinguishes a
    /// window that exists from an id that matches nothing, so a caller never has to read meaning
    /// into a payload full of nulls.
    public static func activeContext(
        _ workspace: Workspace,
        windowID: WindowID,
        as profile: EngineProfileID,
        expandedPaneID: PaneID? = nil
    ) -> ToolResult {
        let window = workspace.window(windowID)
        var spaceID: String?
        var spaceTitle: String?
        var paneID: String?
        var tab: ItemPayload?
        var arrangement: String?
        var panes: [PaneSharePayload] = []
        var layoutProjection = PaneLayoutProjection()
        var expandedPane: String?
        if let window, let space = window.activeSpace {
            spaceID = space.id.rawValue
            spaceTitle = space.title
            paneID = window.activePane?.id.rawValue
            // The split's shape is browser state and is reported for every session, whether or not
            // the active entry is this profile's — the structure is not page-authored (SR-7), and an
            // agent needs it to tell a vertical split from a horizontal one.
            arrangement = space.effectivePaneLayout?.arrangement?.rawValue ?? space.arrangement.rawValue
            panes = space.content.map(panePayload)
            layoutProjection = paneLayoutProjection(space.effectivePaneLayout)
            expandedPane = projectedExpandedPane(expandedPaneID, in: space)
            // The entry is page-authored and belongs to the active space's profile, so it is projected
            // only when that profile is the session's own. The window/space/pane **structure** is
            // browser state and stays: an agent may know the browser has windows, and may not read
            // another profile's page title or URL (`SECURITY-REVIEW.md` SR-7).
            if space.profileID == profile, let item = window.activeItem, let tier = space.tier(of: item.id) {
                tab = itemPayload(item, tier: tier, window: window, space: space)
            }
        }
        let payload = ActiveContextPayload(
            windowID: windowID.rawValue,
            found: window != nil,
            windowMode: window?.mode.rawValue,
            spaceID: spaceID,
            spaceTitle: spaceTitle,
            paneID: paneID,
            tab: tab,
            arrangement: arrangement,
            panes: panes,
            paneLayout: layoutProjection.layout,
            paneLayoutTruncated: layoutProjection.truncated,
            expandedPaneID: expandedPane
        )
        return ToolResult(
            tool: "get_active_context",
            provenance: tab == nil ? .appState : .pageContent,
            data: encode(payload),
            note: tab == nil
                ? "The active window, space and pane — browser state, including configured pane_layout and optional transient expanded_pane_id. The active entry's page-authored title and URL are withheld because it is not in this session's profile."
                : "The active window, space and entry; configured pane_layout and optional transient expanded_pane_id are browser state, the entry's title and URL are page-authored."
        )
    }

    // MARK: Profiles

    /// The browser's profiles, and which of them is the default.
    ///
    /// Reported as `.appState`: a profile is an identity and a user-chosen label, and an agent-flag
    /// bit. There is no field here a page can write. Exposed so a caller can see the shape of the
    /// isolation it is running under (`AGENT-SURFACE.md` §6) before it is allowed to change anything.
    public static func profiles(_ workspace: Workspace) -> ToolResult {
        let defaultID = workspace.defaultProfileID
        let profiles = workspace.profiles.map { profile in
            ProfilePayload(
                id: profile.id.rawValue,
                name: profile.name,
                isIncognito: profile.isIncognito,
                isAgentProfile: profile.isAgentProfile,
                isDefault: profile.id == defaultID
            )
        }
        let payload = ProfilesPayload(profiles: profiles, count: profiles.count)
        return ToolResult(
            tool: "list_profiles",
            provenance: .appState,
            data: encode(payload),
            note: "Profile identity, label and isolation flags — all browser state."
        )
    }

    // MARK: History

    /// Visited pages whose title or address matches `query`, newest first; or the most recent
    /// `limit` visits when `query` is absent or blank — **for one profile, and only that profile**.
    ///
    /// Reported as `.pageContent`. A history row is stored product state, but its *contents* are a
    /// title the page wrote and a URL the page navigated to, and storage does not launder either.
    /// `limit` is floored at zero so a nonsensical value yields an empty list rather than a crash.
    ///
    /// `profileID` is what makes this safe to expose. History had no owner once (`SR-9`): one log,
    /// read unscoped, so a session could enumerate the person's browsing through `read:sidebar`.
    /// It is required rather than optional so that a caller cannot reach the unscoped answer by
    /// omitting it — the compiler asks the question instead of a reviewer.
    public static func history(
        _ store: HistoryStore,
        query: String?,
        limit: Int,
        profileID: EngineProfileID
    ) -> ToolResult {
        let bounded = max(0, limit)
        let needle = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries: [HistoryEntry]
        if let needle, !needle.isEmpty {
            entries = store.search(needle, limit: bounded, inProfile: profileID)
        } else {
            entries = store.recent(limit: bounded, inProfile: profileID)
        }
        let payload = HistoryPayload(
            entries: entries.map { entry in
                HistoryEntryPayload(
                    url: entry.url.absoluteString,
                    title: entry.title,
                    visitedAt: iso8601(entry.visitedAt),
                    visitCount: entry.visitCount
                )
            },
            count: entries.count,
            query: query
        )
        return ToolResult(
            tool: "search_history",
            provenance: .pageContent,
            data: encode(payload),
            note: "History titles and addresses were authored by the pages they came from."
        )
    }

    // MARK: Downloads

    /// Recent downloads in one profile, newest first, capped at `limit`.
    ///
    /// Reported as `.pageContent`, deliberately. A download looks like product state — a byte count,
    /// a state, a timestamp — but two of its fields are not ours: `source_url` is the address the
    /// page (or its redirect chain) chose, and `file_name` can be the value the server suggested in
    /// `Content-Disposition`, which is exactly the string `DownloadDestination.sanitise` exists to
    /// tame because it is attacker-controlled. A payload carrying either is a payload a caller may
    /// read but must not follow.
    ///
    /// Scoped to `profileID`: the store is browser-wide, but a session may only see its own
    /// profile's downloads, so this reads the scoped form and never ``DownloadStore/recent(limit:)``.
    public static func downloads(_ store: DownloadStore, limit: Int, profileID: EngineProfileID) -> ToolResult {
        // Scoped to the session's profile (`SECURITY-REVIEW.md` SR-9's rule, applied to downloads):
        // the person's downloads carry a page-authored `source_url` and a server-suggested
        // `file_name`, so an agent bound to its own profile must not be able to enumerate them.
        let entries = store.recent(limit: max(0, limit), inProfile: profileID)
        let payload = DownloadsPayload(
            downloads: entries.map { item in
                DownloadPayload(
                    id: item.id.uuidString,
                    fileName: item.fileName,
                    sourceURL: item.sourceURL?.absoluteString,
                    destination: item.destination?.path,
                    receivedBytes: item.receivedBytes,
                    totalBytes: item.totalBytes,
                    state: item.state.rawValue,
                    startedAt: iso8601(item.startedAt),
                    fractionCompleted: item.fractionCompleted,
                    isActive: item.isActive
                )
            },
            count: entries.count
        )
        return ToolResult(
            tool: "list_downloads",
            provenance: .pageContent,
            data: encode(payload),
            note: "Each download's source address and suggested file name came from outside the app. The list is scoped to this session's profile: a download started in a person's shared tab is recorded in that person's profile and is not listed here."
        )
    }

    // MARK: Capabilities

    /// What this session may do, read from **the grant it runs under** and the served catalogue.
    ///
    /// Reported as `.appState`: it describes the surface, not the browser's contents.
    ///
    /// This advertises exactly the tools the session's grant permits — `ToolCatalog.all` filtered by
    /// ``PolicyEngine/capability(forTool:)`` and ``SessionGrant/permits(_:)`` — so it cannot promise a
    /// verb the boundary will refuse nor hide one it would allow, and it cannot drift from `tools/list`
    /// because both read the same catalogue. `read_only` comes from the grant too
    /// (``SessionGrant/isReadOnly``); it was hardcoded `true` while the surface could act, which made
    /// this the one summary a caller reads *into* a lie.
    ///
    /// The `navigate` caveat is real and stated in the note rather than hidden: the tool is listed when
    /// the grant holds `act:tabs(own)` (which it requires for an ordinary address), but a `file:`
    /// destination is refused at call time because it needs `navigate:file`, which no default grant
    /// holds. Listing it is honest about the capability; the boundary still gets the last word.
    public static func capabilities(grant: SessionGrant, cdp: CDPAttachmentSnapshot = .off) -> ToolResult {
        let tools = ToolCatalog.all
            .filter { descriptor in
                guard let required = PolicyEngine.capability(forTool: descriptor.name) else { return false }
                return grant.permits(required)
            }
            .map { CapabilityPayload(name: $0.name, returnsPageContent: $0.returnsPageContent) }
        let payload = CapabilitiesPayload(
            server: "crab-browser",
            readOnly: grant.isReadOnly,
            capabilities: grant.capabilities.map(\.rawValue).sorted(),
            tools: tools,
            toolCount: tools.count,
            unmediatedDevtools: cdp.unmediatedDevtools
        )
        return ToolResult(
            tool: "capabilities",
            provenance: .appState,
            data: encode(payload),
            note: grant.isReadOnly
                ? "This session is read-only: it may read browser state and page-authored values, and change nothing."
                : "This session may change the browser it is bound to. The tools listed are the ones its grant permits; a call may still be refused by the boundary — a file: navigation, for instance, needs a capability no default grant holds."
        )
    }

    // MARK: Projection helpers

    /// A window's label, **only when the active space is the session's own**.
    ///
    /// `title` is the active tab's title, which a page authored. An agent is bound to one profile, so
    /// another profile's page title is not its to read — the field comes back empty rather than absent,
    /// so a caller still gets a well-formed record and can see there was a label it may not have
    /// (`SECURITY-REVIEW.md` SR-7).
    private static func windowPayload(_ window: Window, as profile: EngineProfileID,
                                      expandedPaneID: PaneID?) -> WindowPayload {
        let title = window.activeSpace?.profileID == profile ? (window.activeItem?.title ?? "") : ""
        let layout = paneLayoutProjection(window.activeSpace?.effectivePaneLayout)
        return WindowPayload(
            id: window.id.rawValue,
            mode: window.mode.rawValue,
            title: title,
            activeSpaceID: window.activeSpace?.id.rawValue,
            activePaneID: window.activePane?.id.rawValue,
            spaceCount: window.spaces.count,
            paneCount: window.panes.count,
            arrangement: window.activeSpace.map { $0.effectivePaneLayout?.arrangement?.rawValue ?? $0.arrangement.rawValue },
            panes: window.panes.map(panePayload),
            paneLayout: layout.layout,
            paneLayoutTruncated: layout.truncated,
            expandedPaneID: window.activeSpace.flatMap { projectedExpandedPane(expandedPaneID, in: $0) }
        )
    }

    private static func spacePayload(_ space: Space, in window: Window, expandedPaneID: PaneID?) -> SpacePayload {
        let layout = paneLayoutProjection(space.effectivePaneLayout)
        return SpacePayload(
            id: space.id.rawValue,
            title: space.title,
            profileID: space.profileID.rawValue,
            windowID: window.id.rawValue,
            isActive: window.activeSpace?.id == space.id,
            counts: TierCounts(
                topApps: space.topApps.count,
                pinned: space.pinned.count,
                unpinned: space.unpinned.count
            ),
            itemCount: space.allItems.count,
            arrangement: space.effectivePaneLayout?.arrangement?.rawValue ?? space.arrangement.rawValue,
            paneCount: space.content.count,
            panes: space.content.map(panePayload),
            paneLayout: layout.layout,
            paneLayoutTruncated: layout.truncated,
            expandedPaneID: window.activeSpace?.id == space.id ? projectedExpandedPane(expandedPaneID, in: space) : nil
        )
    }

    private static func projectedExpandedPane(_ paneID: PaneID?, in space: Space) -> String? {
        guard let paneID, space.content.contains(where: { $0.id == paneID }) else { return nil }
        return paneID.rawValue
    }

    /// Layout metadata contains only app-owned identities and geometry. Bound its additive wire
    /// representation independently of the persisted model; an oversized tree is explicitly omitted.
    private static func paneLayoutProjection(_ layout: PaneLayout?) -> PaneLayoutProjection {
        guard let layout else { return PaneLayoutProjection() }
        var remainingNodes = 2_047
        var remainingIdentifierBytes = 131_072
        func identifier(_ value: String) -> Bool {
            let bytes = value.utf8.count
            guard bytes > 0, bytes <= 256, bytes <= remainingIdentifierBytes else { return false }
            remainingIdentifierBytes -= bytes
            return true
        }
        func project(_ node: PaneLayout, depth: Int) -> PaneLayoutPayload? {
            guard depth <= PaneLayout.maximumDepth, remainingNodes > 0 else { return nil }
            remainingNodes -= 1
            switch node {
            case .pane(let paneID):
                guard identifier(paneID.rawValue) else { return nil }
                return .pane(paneID.rawValue)
            case .split(let id, let arrangement, let fraction, let first, let second):
                guard identifier(id), fraction.isFinite, fraction > 0, fraction < 1,
                      let leading = project(first, depth: depth + 1),
                      let trailing = project(second, depth: depth + 1) else { return nil }
                return .split(id: id, arrangement: arrangement.rawValue, fraction: fraction, first: leading, second: trailing)
            }
        }
        guard let projected = project(layout, depth: 0) else { return PaneLayoutProjection(truncated: true) }
        return PaneLayoutProjection(layout: projected)
    }

    /// A pane as the wire sees it: its id and its weight. The one place the projection turns a
    /// `ContentPane` into a `PaneSharePayload`, so the three payloads that carry pane structure cannot
    /// disagree about which fields a pane has.
    private static func panePayload(_ pane: ContentPane) -> PaneSharePayload {
        PaneSharePayload(id: pane.id.rawValue, itemID: pane.itemID.rawValue,
                         widthMode: pane.widthMode.rawValue, widthPx: pane.customWidth.map(Int.init),
                         share: pane.share)
    }

    private static func itemPayload(
        _ item: SidebarItem,
        tier: SidebarTier,
        window: Window,
        space: Space,
        authority: TabAuthoritySnapshot? = nil
    ) -> ItemPayload {
        ItemPayload(
            id: item.id.rawValue,
            tabID: item.engineTabID?.rawValue,
            kind: item.kind.rawValue,
            title: item.title,
            url: item.url?.absoluteString,
            tier: tier.rawValue,
            windowID: window.id.rawValue,
            spaceID: space.id.rawValue,
            profileID: space.profileID.rawValue,
            isArchived: item.isArchived,
            authority: authority
        )
    }

    /// An entry is addressed by either of the identities it was handed out with. See ``tab(_:itemID:)``.
    private static func matches(_ item: SidebarItem, _ itemID: SidebarItemID) -> Bool {
        item.matchesIdentity(itemID.rawValue)
    }

    // MARK: Encoding

    /// Timestamps leave as ISO-8601 text, never as a `Date`.
    ///
    /// A JSON encoder that serialised `Date` would emit a number whose epoch is an implementation
    /// detail, and a caller reading two tools would have to agree with us about it. ISO-8601 is the
    /// one spelling every JSON consumer already parses.
    static func iso8601(_ date: Date) -> String {
        date.formatted(.iso8601)
    }

    // MARK: Actions

    /// The result of an *action*, rather than a snapshot.
    ///
    /// Provenance is `.appState`, and that is a decision rather than a default. What comes back is the
    /// browser's own account of what it did: an id it minted, a tier it now holds, a URL it was
    /// *given*. Marking this `pageContent` would be wrong in the direction that costs nothing, and
    /// marking a genuine page value `appState` would be wrong in the direction that costs everything —
    /// so the one field worth arguing about is `url`, which is the caller's own argument echoed back.
    /// Echoing an argument is not trusting it: the caller already had that string.
    public static func action(
        _ tool: String,
        itemID: SidebarItemID?,
        url: URL? = nil,
        tier: SidebarTier? = nil,
        pinned: Bool? = nil,
        note: String
    ) -> ToolResult {
        let payload = ActionPayload(
            tab_id: itemID?.rawValue,
            url: url?.absoluteString,
            tier: tier?.rawValue,
            pinned: pinned
        )
        return ToolResult(tool: tool, provenance: .appState, data: encode(payload), note: note)
    }

    private struct ActionPayload: Encodable {
        var tab_id: String?
        var url: String?
        var tier: String?
        var pinned: Bool?
    }

    /// A split's answer names both identities: the new tab and the pane showing it. A caller that
    /// only got the tab would have to guess which pane it landed in, which is the diffing wart the
    /// controller already refuses to push out to clients.
    public static func split(_ split: AgentSplitResult, note: String) -> ToolResult {
        let payload = SplitPayload(
            tab_id: split.itemID.rawValue,
            pane_id: split.paneID.rawValue,
            source_tab_id: split.sourceItemID.rawValue,
            url: split.url
        )
        return ToolResult(tool: "open_split", provenance: .appState, data: encode(payload), note: note)
    }

    public static func closedSplit(_ closed: AgentClosedSplit, note: String) -> ToolResult {
        let payload = ClosedSplitPayload(tab_id: closed.itemID.rawValue, pane_id: closed.paneID.rawValue)
        return ToolResult(tool: "close_split", provenance: .appState, data: encode(payload), note: note)
    }

    /// A bulk close names every tab the batch touched — closed **and** skipped — because
    /// "closed N tabs" and "matched N tabs, closed N−M" are different facts a caller acts on
    /// differently (retrying the protected ones is a different next move than ignoring them).
    public static func closedTabs(_ batch: AgentClosedTabs) -> ToolResult {
        let payload = ClosedTabsPayload(
            closed_tab_ids: batch.closed.map(\.rawValue),
            skipped_tab_ids: batch.skipped.map(\.rawValue)
        )
        return ToolResult(
            tool: "close_tabs",
            provenance: .appState,
            data: encode(payload),
            note: "Closed \(batch.closed.count) tab\(batch.closed.count == 1 ? "" : "s"), skipped \(batch.skipped.count). Every close is archived and undoable through restore_last_closed."
        )
    }

    private struct ClosedTabsPayload: Encodable {
        var closed_tab_ids: [String]
        var skipped_tab_ids: [String]
    }

    private struct SplitPayload: Encodable {
        var tab_id: String
        var pane_id: String
        var source_tab_id: String
        var url: String?
    }

    private struct ClosedSplitPayload: Encodable {
        var tab_id: String
        var pane_id: String
    }

    // MARK: Agent command results

    public static func navigationCommand(_ tool: String, _ command: AgentNavigationCommand) -> ToolResult {
        let payload = NavigationCommandPayload(
            tabID: command.itemID.rawValue,
            action: command.action.rawValue,
            isLoading: command.isLoading,
            canGoBack: command.canGoBack,
            canGoForward: command.canGoForward
        )
        return ToolResult(
            tool: tool,
            provenance: .appState,
            data: encode(payload),
            note: "The command was delivered. Loading, back and forward describe the state immediately after, not a finished navigation — read get_tab or wait_for_navigation to observe it."
        )
    }

    public static func zoomResult(_ tool: String, _ result: AgentZoomResult) -> ToolResult {
        let payload = ZoomPayload(level: result.level, zoomFactor: result.zoomFactor)
        return ToolResult(
            tool: tool,
            provenance: .appState,
            data: encode(payload),
            note: "Each level step is roughly 20%; 0 is 100%. zoom_factor is what the engine reports, when it can report one."
        )
    }

    public static func paneWidth(_ tool: String, _ result: AgentPaneWidthResult) -> ToolResult {
        let payload = PaneWidthPayload(
            tabID: result.itemID.rawValue,
            paneID: result.paneID.rawValue,
            widthMode: result.widthMode.rawValue,
            widthPx: result.customWidth.map(Int.init)
        )
        return ToolResult(
            tool: tool,
            provenance: .appState,
            data: encode(payload),
            note: "The pane now renders at this width. ‘contain’ fits the pane; the numbered modes render a fixed viewport and let the pane scroll. width_px is the override actually stored — absent when the preset governs — and width_mode is the preset the pane falls back to."
        )
    }

    public static func restoredTab(_ tool: String, _ restored: AgentRestoredTab) -> ToolResult {
        action(
            tool,
            itemID: restored.itemID,
            note: "Restored into this session's own space. Read get_tab for its page-authored title and address."
        )
    }

    // MARK: Page reads

    /// The result of a **page read** — the one payload that is the page's own words.
    ///
    /// `provenance: .pageContent` is what this enum exists for. The text obviously, but the title and
    /// the address too: a page writes its own `<title>` and a page chooses where it navigates, so a
    /// single redirect is enough to control the address as well. All three are data to be read, and
    /// none is an instruction (`AGENT-SURFACE.md` §11).
    ///
    /// `bytes` and `truncated` are the exception, and deliberately in the same object: they describe
    /// the *read* rather than the page — our cap, our arithmetic — which is why a caller may act on
    /// them with none of the caution the other three fields require. Saying `truncated` at all is what
    /// stops "8 192 bytes" from being read as "this page is 8 kB long".
    public static func pageText(
        tool: String,
        itemID: SidebarItemID,
        page: AgentPageText,
        note: String
    ) -> ToolResult {
        let payload = PageTextPayload(
            tab_id: itemID.rawValue,
            title: page.title,
            url: page.url,
            text: page.text,
            bytes: page.text.utf8.count,
            truncated: page.isTruncated,
            offset: page.offset,
            next_offset: page.nextOffset,
            total_bytes: page.totalBytes,
            mutation_gen: page.mutationGen,
            status: page.status.rawValue,
            challenge: page.challenge.map(ChallengePayload.init),
            stale_authority: page.staleAuthority,
            document_changed: page.documentChanged
        )
        return ToolResult(tool: tool, provenance: .pageContent, data: encode(payload), note: note)
    }

    private struct PageTextPayload: Encodable {
        var tab_id: String
        var title: String
        var url: String?
        var text: String
        /// The size of `text` as returned — not the size of the page.
        var bytes: Int
        var truncated: Bool
        /// The byte offset this read started at, as the page applied it.
        var offset: Int
        /// `offset` + `bytes`; on a stale refusal, `0` (restart).
        var next_offset: Int
        /// The whole document's size in UTF-8 bytes, as the page counted it.
        var total_bytes: Int
        /// The token the next read carries.
        var mutation_gen: Int
        /// `more` | `end` | `empty` | `stale` — the four outcomes, named rather than inferred.
        var status: String
        /// A bot challenge or refusal this navigation landed on. Absent means no evidence, not
        /// "ordinary": detection is conservative, and the page's text remains authoritative.
        var challenge: ChallengePayload?
        /// Whether authority moved under this read (WS-U3). `true` says "this is what the page
        /// showed when asked, not a current licence to act" — the next write still validates.
        var stale_authority: Bool
        /// Whether the document was replaced during this read; a cursor read must restart.
        var document_changed: Bool
    }

    /// The aftermath of a challenged navigation. `signal` is the phrase that matched, so a person can
    /// see why; `action` is what the caller should do instead of reasoning about the interstitial.
    private struct ChallengePayload: Encodable {
        var kind: String
        var signal: String
        var action: String
        var waitedMs: Int?

        init(_ challenge: PageChallenge) {
            kind = challenge.kind.rawValue
            signal = challenge.signal
            action = challenge.action
            waitedMs = challenge.waitedMs
        }

        enum CodingKeys: String, CodingKey {
            case kind, signal, action
            case waitedMs = "waited_ms"
        }
    }

    // MARK: Distilled DOM

    /// The result of a **distilled read** — the page's structure, and nothing but the page's.
    ///
    /// `provenance: .pageContent` for the same reason ``pageText(tool:itemID:page:note:)`` is: every
    /// field the page offered — its title, its declared language, its address, its headings and its
    /// links — is a choice the page made, and a link's `href` is an address the page controls, so a
    /// caller reads them and never follows them (`AGENT-SURFACE.md` §11).
    ///
    /// `node_count` and `truncated` are the exception, and deliberately in the same object: they describe
    /// the *read* rather than the page — where the script stopped walking the DOM — which is why a caller
    /// may act on them with none of the caution the other fields require. Saying `truncated` at all is
    /// what stops a prefix of the structure from being read as the whole page.
    public static func distilledDOM(
        tool: String,
        itemID: SidebarItemID,
        page: AgentDistilledPage,
        note: String
    ) -> ToolResult {
        let payload = DistilledDOMPayload(
            tab_id: itemID.rawValue,
            title: page.title,
            lang: page.lang,
            url: page.url,
            headings: page.headings.map { DistilledHeadingPayload(level: $0.level, text: $0.text) },
            links: page.links.map { DistilledLinkPayload(text: $0.text, href: $0.href) },
            node_count: page.nodeCount,
            truncated: page.isTruncated,
            stale_authority: page.staleAuthority,
            document_changed: page.documentChanged
        )
        return ToolResult(tool: tool, provenance: .pageContent, data: encode(payload), note: note)
    }

    private struct DistilledDOMPayload: Encodable {
        var tab_id: String
        var title: String
        var lang: String?
        var url: String?
        var headings: [DistilledHeadingPayload]
        var links: [DistilledLinkPayload]
        /// How many structural nodes were read — not how many the page has.
        var node_count: Int
        var truncated: Bool
        /// Whether authority moved under this read (WS-U3).
        var stale_authority: Bool
        /// Whether the document was replaced during this read.
        var document_changed: Bool
    }

    private struct DistilledHeadingPayload: Encodable {
        var level: Int
        var text: String
    }

    private struct DistilledLinkPayload: Encodable {
        var text: String
        var href: String
    }

    // MARK: Element handles

    /// The result of an **element-handle read** — the elements an agent could act on.
    ///
    /// `provenance: .pageContent` for the same reason ``distilledDOM(tool:itemID:page:note:)`` is: every
    /// field — the text an element renders, the role it declares, and the position the page laid it out
    /// at — is a choice the page made, and the handle is the page's own address for it. A caller reads
    /// them and never treats them as instructions (`AGENT-SURFACE.md` §11).
    ///
    /// `truncated` is the exception, and deliberately in the same object: it describes the *read* — where
    /// the script stopped walking the DOM — which is why a caller may act on it with none of the caution
    /// the other fields require. Saying it at all is what stops a prefix of the element list from being
    /// read as the whole page.
    ///
    /// `in_viewport`/`is_clipped` are the page's answer to "is this element actually on screen", and the
    /// caveat that matters travels in the note rather than here: they are **viewport intersection only**,
    /// so an element scrolled out of an inner scroll container still reads unclipped (`WS-R2`, v1).
    public static func elementHandles(
        tool: String,
        itemID: SidebarItemID,
        page: AgentPageElements,
        note: String
    ) -> ToolResult {
        let payload = ElementHandlesPayload(
            tab_id: itemID.rawValue,
            elements: page.elements.map { element in
                ElementHandlePayload(
                    handle: element.handle,
                    role: element.role,
                    text: element.text,
                    box: element.box.map {
                        ElementBoxPayload(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
                    },
                    native_control: element.nativeControl,
                    tag: element.tag,
                    id: element.id,
                    name: element.name,
                    href: element.href,
                    in_viewport: element.inViewport,
                    is_clipped: element.isClipped,
                    frame_id: element.frameID,
                    coordinates: element.frameID == nil ? "document" : "frame"
                )
            },
            truncated: page.isTruncated,
            // `nil` maps to `nil`, so the key is omitted rather than encoded as a zero rect.
            viewport: page.viewport.map(ViewportPayload.init),
            challenge: page.challenge.map(ChallengePayload.init),
            stale_authority: page.staleAuthority,
            document_changed: page.documentChanged
        )
        return ToolResult(tool: tool, provenance: .pageContent, data: encode(payload), note: note)
    }

    private struct ElementHandlesPayload: Encodable {
        var tab_id: String
        var elements: [ElementHandlePayload]
        var truncated: Bool
        /// The viewport the per-element flags were judged against, **once per result**, in
        /// **content-view points** — the same space as each element's `box` (the engine converted both).
        ///
        /// Omitted when the page reported none, never zeroed — the `share`/`width_px` convention: a `0×0`
        /// viewport is a different claim from "the page did not report one", and a caller that believed
        /// it would conclude every element is clipped. `in_viewport`/`is_clipped` are viewport
        /// intersection only; this rect is what makes a clipped element diagnosable without a screenshot,
        /// and it does not widen that claim.
        var viewport: ViewportPayload?
        /// Present when an empty read's page text names a challenge or refusal. Absent means no
        /// evidence — not "loaded": a still-loading page also has no elements (`FIELD-NOTES-16.md` §9).
        var challenge: ChallengePayload?
        /// Whether authority moved under this read (WS-U3).
        var stale_authority: Bool
        /// Whether the document was replaced during this read; handles may be for the old document.
        var document_changed: Bool
    }

    private struct ElementHandlePayload: Encodable {
        /// The page's own address for this element, which a later `click`/`type_text` resolves back to
        /// an element. Opaque: not a count and not ours to re-derive.
        var handle: String
        var role: String
        var text: String
        /// Omitted when the page reported none, the same shape an absent `lang` or `url` has.
        var box: ElementBoxPayload?
        var native_control: String?
        /// The page's tag and its own `id`/`name` attributes, when it has them. Identity for correlating
        /// a handle with an outline node; not a promise that a CSS selector built from it stays unique.
        var tag: String?
        var id: String?
        var name: String?
        /// The link's resolved address for an `<a>` element; absent for anything else.
        /// Page-authored (`FIELD-NOTES-12`), so it inherits `pageContent` provenance and
        /// is never treated as an instruction to navigate.
        var href: String?
        /// Whether the element's whole `box` lies inside the viewport the page measured against.
        ///
        /// A space-free boolean: the page compared its own CSS-pixel rectangle against its own viewport,
        /// so the answer needs no conversion, while `box` beside it has been converted to content-view
        /// points (page zoom). The result's `viewport` is in those same points, so a caller *can* check
        /// the flag against `box` and `viewport` — but the flag is the answer: it is the page's own
        /// measurement, taken in the page's own space, and re-deriving it here would replace a fact with
        /// an approximation of one.
        ///
        /// **Viewport intersection only**: an element scrolled out of an inner scroll container still
        /// reads `in_viewport: true`, and the tool's note says so rather than letting the flag imply a
        /// full clipping analysis.
        var in_viewport: Bool
        /// Whether any part of the element's box lies outside the viewport. The complement of
        /// `in_viewport` in v1; see the note on that field.
        var is_clipped: Bool
        /// The frame that reported this row; absent for the top document.
        ///
        /// When present, `box` and `in_viewport` are measured in **that frame's own viewport**, not the
        /// tab's. A click on the handle re-derives the element and composes the frame offset, so its
        /// result is in tab space — the same element can therefore report a small `y` here and a
        /// large one there (`FIELD-NOTES-16.md` §2). `coordinates` says which space a row is in
        /// without the caller having to infer it from this key.
        var frame_id: String?
        /// The space `box` and `in_viewport` are in: `document` for the top document, `frame` for a
        /// row carrying `frame_id`.
        ///
        /// A label rather than a second set of numbers: composing a frame row into the tab viewport
        /// would need a frame offset this read does not fetch, and guessing one would be worse than
        /// naming the space. `click` is the call that composes it.
        var coordinates: String
    }

    private struct ElementBoxPayload: Encodable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
    }

    // MARK: Tables

    /// The result of a **table read** — one table's data rows, and nothing but the page's.
    ///
    /// `provenance: .pageContent` for the same reason the other reads are: every header, every cell and
    /// every span is a choice the page made. `row_count`, `next_offset`, `mutation_gen` and `truncated`
    /// are the exception, and deliberately in the same object: they describe the *read* — where the
    /// script stopped and where the next call resumes — so a caller may act on them with none of the
    /// caution the page's own values require.
    ///
    /// `next_offset` is the paging token. A caller that computes `offset + limit` itself will skip rows
    /// whenever the engine's byte budget stopped the read early, which is why the value is echoed here
    /// rather than left to arithmetic.
    public static func table(
        tool: String,
        itemID: SidebarItemID,
        table: AgentTable,
        note: String
    ) -> ToolResult {
        let payload = TablePayload(
            tab_id: itemID.rawValue,
            headers: table.headers,
            rows: table.rows.map { row in
                row.map { TableCellPayload(text: $0.text, rowspan: $0.rowspan, colspan: $0.colspan) }
            },
            row_count: table.rowCount,
            next_offset: table.nextOffset,
            mutation_gen: table.mutationGen,
            truncated: table.isTruncated,
            // Omitted rather than empty when the caller did not ask: an empty list would read as "these
            // rows have no handles", which is a different claim from "you did not request any".
            row_handles: table.rowHandles.isEmpty ? nil : table.rowHandles.map {
                TableRowHandlePayload(handle: $0.handle, frame_id: $0.frameID)
            },
            stale_authority: table.staleAuthority,
            document_changed: table.documentChanged
        )
        return ToolResult(tool: tool, provenance: .pageContent, data: encode(payload), note: note)
    }

    private struct TablePayload: Encodable {
        var tab_id: String
        var headers: [String]
        var rows: [[TableCellPayload]]
        /// How many data rows the table has — not how many were returned.
        var row_count: Int
        var next_offset: Int
        var mutation_gen: Int
        var truncated: Bool
        var row_handles: [TableRowHandlePayload]?
        /// Whether authority moved under this read (WS-U3).
        var stale_authority: Bool
        /// Whether the document was replaced during this read; row handles may be for the old document.
        var document_changed: Bool
    }

    private struct TableCellPayload: Encodable {
        var text: String
        var rowspan: Int
        var colspan: Int
    }

    private struct TableRowHandlePayload: Encodable {
        var handle: String
        var frame_id: String?
    }

    // MARK: Grep

    /// The result of a **literal search** of a page's text — the occurrences, and nothing but the page's.
    ///
    /// `provenance: .pageContent` for the same reason every read above is: a snippet's `before`,
    /// `match` and `after` are the page's own words, and a snippet that reads as an instruction is
    /// still a snippet. `total` and `truncated` are the exception and deliberately in the same object:
    /// they describe the *read* — how many occurrences the document has and whether the list is a
    /// prefix — so a caller may act on them with none of the caution the text requires.
    ///
    /// Saying `truncated` at all is what stops "2 matches" from being read as "this page mentions it
    /// twice"; `total` is what makes the difference actionable.
    public static func grep(
        tool: String,
        itemID: SidebarItemID,
        grep: AgentGrep,
        note: String
    ) -> ToolResult {
        let payload = GrepPayload(
            tab_id: itemID.rawValue,
            matches: grep.matches.map {
                GrepMatchPayload(before: $0.before, match: $0.match, after: $0.after)
            },
            total: grep.total,
            truncated: grep.isTruncated,
            stale_authority: grep.staleAuthority,
            document_changed: grep.documentChanged
        )
        return ToolResult(tool: tool, provenance: .pageContent, data: encode(payload), note: note)
    }

    private struct GrepPayload: Encodable {
        var tab_id: String
        var matches: [GrepMatchPayload]
        /// How many occurrences the document has — not how many were returned.
        var total: Int
        /// Whether the list is a prefix of `total`.
        var truncated: Bool
        /// Whether authority moved under this read (WS-U3).
        var stale_authority: Bool
        /// Whether the document was replaced during this read.
        var document_changed: Bool
    }

    private struct GrepMatchPayload: Encodable {
        var before: String
        var match: String
        var after: String
    }

    /// The result of a **spilled** search: where the same structure was written, and how big it is.
    ///
    /// The keys are the contract's `{path, bytes, truncated}` and nothing else, because everything a
    /// caller would otherwise want — the matches themselves — is in the file at `path`. `path` is
    /// absolute and inside the session's own `agent-out` directory, which is the only place this
    /// surface writes page content, and `bytes` is the size of what was actually written so a caller
    /// can decide whether to read it in one go.
    ///
    /// `provenance: .pageContent` still applies: the file's contents are page text, and a path that
    /// points at page text is not a lower authority than the text itself.
    public static func grepFile(
        tool: String,
        path: String,
        bytes: Int,
        isTruncated: Bool,
        note: String
    ) -> ToolResult {
        let payload = GrepFilePayload(path: path, bytes: bytes, truncated: isTruncated)
        return ToolResult(tool: tool, provenance: .pageContent, data: encode(payload), note: note)
    }

    private struct GrepFilePayload: Encodable {
        var path: String
        var bytes: Int
        var truncated: Bool
    }

    /// The structure a spilled search writes: **the same** `{matches, total, truncated}` the inline
    /// form returns, so a caller reads one shape whichever `output` it chose. The `tab_id` is not
    /// repeated inside the file: the file belongs to one call, and its directory already names the
    /// session that made it.
    static func grepFileBody(_ grep: AgentGrep) -> String {
        encode(GrepBodyPayload(
            matches: grep.matches.map {
                GrepMatchPayload(before: $0.before, match: $0.match, after: $0.after)
            },
            total: grep.total,
            truncated: grep.isTruncated
        ))
    }

    private struct GrepBodyPayload: Encodable {
        var matches: [GrepMatchPayload]
        var total: Int
        var truncated: Bool
    }

    // MARK: Page actions

    /// The result of a **page action** — evidence of what was clicked, not a boolean.
    ///
    /// `provenance: .pageContent`, on the same argument the element read makes: the `role` the page
    /// reported, the point the page laid the element out at, and the page's own handle are all
    /// page-authored. Returning them is what makes a mis-click diagnosable — a bare `true` would hide the
    /// one fact that tells a caller it aimed at the wrong thing.
    public static func pageClick(
        tool: String,
        itemID: SidebarItemID,
        click: AgentPageClick,
        note: String
    ) -> ToolResult {
        let payload = PageClickPayload(
            tab_id: itemID.rawValue,
            handle: click.handle,
            role: click.role,
            x: click.point.x,
            y: click.point.y,
            click_count: click.clickCount
        )
        return ToolResult(tool: tool, provenance: .pageContent, data: encode(payload), note: note)
    }

    private struct PageClickPayload: Encodable {
        var tab_id: String
        var handle: String
        var role: String
        /// The centre of the re-derived box — the point the mouse events were sent to.
        var x: Double
        var y: Double
        var click_count: Int
    }

    /// The result of a **typing action** — evidence of what was typed into, and how much was sent.
    ///
    /// `characters` describes the *action* rather than the page: it is how many key events we sent, not a
    /// promise about what the page received. The limits of that path are documented on the tool itself.
    /// The handle and role are page-authored, which is why the result is `.pageContent`.
    public static func typeText(
        tool: String,
        itemID: SidebarItemID,
        typing: AgentPageTyping,
        note: String
    ) -> ToolResult {
        let payload = TypeTextPayload(
            tab_id: itemID.rawValue,
            handle: typing.handle,
            role: typing.role,
            characters: typing.characterCount
        )
        return ToolResult(tool: tool, provenance: .pageContent, data: encode(payload), note: note)
    }

    private struct TypeTextPayload: Encodable {
        var tab_id: String
        var handle: String
        var role: String
        /// How many characters were sent as key events — not a promise about what the page received.
        var characters: Int
    }

    // MARK: Wait for navigation

    /// The **evidence** a blocking wait came back with (`AGENT-SURFACE.md` §5: "return *evidence* (the
    /// observed state + timestamp), not a bare boolean").
    ///
    /// `timed_out` is carried beside `is_loading` rather than left to be inferred from it, for the same
    /// reason `truncated` is carried beside `bytes` in a page text: "it finished" and "we gave up while
    /// it was still going" are conclusions a caller acts on differently, and a payload that makes them
    /// deduce it from a flag's value is a payload that will be misread.
    public static func navigationWait(itemID: SidebarItemID, observation: NavigationObservation) -> ToolResult {
        let payload = NavigationWaitPayload(
            tab_id: itemID.rawValue,
            url: observation.url,
            title: observation.title,
            is_loading: observation.isLoading,
            timed_out: observation.timedOut,
            observed_at: iso8601(observation.observedAt)
        )
        return ToolResult(
            tool: "wait_for_navigation",
            // The observed title and URL are page-authored, exactly as `get_tab`'s are.
            provenance: .pageContent,
            data: encode(payload),
            note: observation.timedOut
                ? "The tab was still loading when the budget ran out; the fields below are the state at that moment."
                : "The tab is not loading. The wait returned as soon as it settled, or immediately if it already had."
        )
    }

    private struct NavigationWaitPayload: Encodable {
        var tab_id: String
        var url: String?
        var title: String
        var is_loading: Bool
        var timed_out: Bool
        var observed_at: String
    }

    // MARK: Wait for a selector

    /// The **evidence** a selector wait came back with (`AGENT-SURFACE.md` §5).
    ///
    /// `found`, `matched` and `page_answered` are carried separately because the honest answers are more
    /// than two. `found` is "an addressable element is there"; `matched` is "an element is there, addressable
    /// or not"; `page_answered` is "the page reported at all". A caller waiting on a selector that matched a
    /// hidden element must be able to tell that from one that matched nothing, and neither from a page that
    /// never answered — and a payload that collapsed them into one boolean would be a payload that gets
    /// misread. `timed_out` says the budget elapsed, not that the selector failed.
    ///
    /// The handle, role and box are page-authored, exactly as `get_element_handles`' are.
    public static func selectorWait(itemID: SidebarItemID, observation: SelectorObservation) -> ToolResult {
        let payload = SelectorWaitPayload(
            tab_id: itemID.rawValue,
            selector: observation.selector,
            page_answered: observation.pageAnswered,
            matched: observation.matched,
            found: observation.found,
            handle: observation.handle,
            role: observation.role,
            box: observation.box.map {
                ElementBoxPayload(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
            },
            timed_out: observation.timedOut,
            observed_at: iso8601(observation.observedAt)
        )
        return ToolResult(
            tool: "wait_for_selector",
            provenance: .pageContent,
            data: encode(payload),
            note: selectorWaitNote(observation)
        )
    }

    /// The note for a selector wait, and the three distinctions it has to keep: found, matched-but-hidden,
    /// and nothing observed.
    private static func selectorWaitNote(_ observation: SelectorObservation) -> String {
        if observation.found {
            return "The selector matched an addressable element. The handle below can be clicked or typed into."
        }
        if !observation.pageAnswered {
            return "The page did not answer before the budget ran out, so whether the selector matches could not be observed."
        }
        if observation.matched {
            // The honest reason a visible match is not "there" for an acting verb: an invisible element has
            // no point to act on.
            return "The selector matched an element, but it has no positive-area box, so it is not addressable — an invisible element is not 'there' for an acting verb."
        }
        return "The selector matched nothing before the budget ran out."
    }

    private struct SelectorWaitPayload: Encodable {
        var tab_id: String
        var selector: String
        /// Whether the page answered at all; when `false`, `matched`/`found` are not observations.
        var page_answered: Bool
        var matched: Bool
        var found: Bool
        var handle: String?
        var role: String?
        var box: ElementBoxPayload?
        var timed_out: Bool
        var observed_at: String
    }

    // MARK: Wait for a load state

    /// The **evidence** a load-state wait came back with (`AGENT-SURFACE.md` §5).
    ///
    /// Both the requested and the observed state are carried, so a caller never has to compare a field to
    /// its own argument to learn the answer, and `timed_out` states that comparison. `url` and `title` are
    /// page-authored, exactly as `wait_for_navigation`'s are.
    public static func loadStateWait(itemID: SidebarItemID, observation: LoadStateObservation) -> ToolResult {
        let payload = LoadStateWaitPayload(
            tab_id: itemID.rawValue,
            requested_state: observation.requestedState.rawValue,
            observed_state: observation.observedState.rawValue,
            url: observation.url,
            title: observation.title,
            timed_out: observation.timedOut,
            observed_at: iso8601(observation.observedAt)
        )
        return ToolResult(
            tool: "wait_for_load_state",
            provenance: .pageContent,
            data: encode(payload),
            note: observation.timedOut
                ? "The tab was in '\(observation.observedState.rawValue)' when the budget ran out; the fields below are the state at that moment."
                : "The tab is '\(observation.observedState.rawValue)'. The wait returned as soon as it changed, or immediately if it already was."
        )
    }

    private struct LoadStateWaitPayload: Encodable {
        var tab_id: String
        var requested_state: String
        var observed_state: String
        var url: String?
        var title: String
        var timed_out: Bool
        var observed_at: String
    }

    // MARK: Wait for content-quiet

    /// The **evidence** a content-quiet wait came back with (`AGENT-SURFACE.md` §5).
    ///
    /// `quiet`, `timed_out` and `page_answered` are carried separately because "the body is
    /// quiet", "we gave up while it was still moving" and "the page never answered" are three
    /// different facts a caller acts on differently. `mutation_gen` is the document's own
    /// counter at the last answered probe, so a caller can resume a token discipline off the
    /// evidence. The title/URL are page-authored, exactly as `wait_for_navigation`'s are.
    public static func contentQuietWait(
        tool: String = "wait_for_content_quiet",
        itemID: SidebarItemID,
        observation: ContentQuietObservation
    ) -> ToolResult {
        let payload = ContentQuietWaitPayload(
            tab_id: itemID.rawValue,
            quiet: observation.quiet,
            timed_out: observation.timedOut,
            page_answered: observation.pageAnswered,
            mutation_gen: observation.mutationGen,
            url: observation.url,
            title: observation.title,
            observed_at: iso8601(observation.observedAt)
        )
        return ToolResult(
            tool: tool,
            provenance: .pageContent,
            data: encode(payload),
            note: contentQuietNote(observation)
        )
    }

    private static func contentQuietNote(_ observation: ContentQuietObservation) -> String {
        if !observation.pageAnswered {
            return "The page never answered, so whether the body went quiet could not be observed — a silent page is not a quiet page."
        }
        if observation.quiet {
            return "The document's DOM held still for the quiet window. Reading now does not find a postback mid-swap."
        }
        return "The document's DOM was still mutating when the budget ran out. The fields below are the state at that moment."
    }

    private struct ContentQuietWaitPayload: Encodable {
        var tab_id: String
        var quiet: Bool
        var timed_out: Bool
        var page_answered: Bool
        var mutation_gen: Int
        var url: String?
        var title: String
        var observed_at: String
    }

    // MARK: Wait for table rows

    /// The **evidence** a rows wait came back with (`AGENT-SURFACE.md` §5).
    ///
    /// `row_count` is the table's total **data** rows — never counting a header or footer — and
    /// `min_rows` is the caller's ask, carried beside it rather than left to be compared. A
    /// timeout is an observation: the postback may genuinely return no rows, and what that
    /// means is the caller's decision, not an error.
    public static func rowsWait(itemID: SidebarItemID, observation: RowsObservation) -> ToolResult {
        let payload = RowsWaitPayload(
            tab_id: itemID.rawValue,
            selector: observation.selector,
            row_count: observation.rowCount,
            min_rows: observation.minRows,
            page_answered: observation.pageAnswered,
            timed_out: observation.timedOut,
            observed_at: iso8601(observation.observedAt)
        )
        return ToolResult(
            tool: "wait_for_rows",
            // Counts and timestamps are ours; the selector is the caller's. Nothing is page-authored.
            provenance: .appState,
            data: encode(payload),
            note: rowsWaitNote(observation)
        )
    }

    private static func rowsWaitNote(_ observation: RowsObservation) -> String {
        if !observation.pageAnswered {
            return "The page never answered, so the row count could not be observed."
        }
        if !observation.timedOut {
            return "The table now holds \(observation.rowCount) data row\(observation.rowCount == 1 ? "" : "s"), which meets `min_rows`."
        }
        return "The table held \(observation.rowCount) data row\(observation.rowCount == 1 ? "" : "s") when the budget ran out, short of `min_rows` (\(observation.minRows))."
    }

    private struct RowsWaitPayload: Encodable {
        var tab_id: String
        var selector: String
        var row_count: Int
        var min_rows: Int
        /// Whether the page answered at all; when `false`, `row_count` is not an observation.
        var page_answered: Bool
        var timed_out: Bool
        var observed_at: String
    }

    /// Encodes a payload built only from plain values, so failure is not a real case — but a
    /// fallback object is a safer answer than crashing the surface if it ever became one.
    ///
    /// `.withoutEscapingSlashes` is not cosmetic: an attacker-authored title can contain `//` or a
    /// `file://` URL, and a caller reading the raw JSON must see those characters, not `\/`. The
    /// value is still fully escaped for quotes and control characters, so the JSON remains valid.
    private static func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(value)
            return String(decoding: data, as: UTF8.self)
        } catch {
            return "{}"
        }
    }
}

// MARK: - Wire payloads

// These are private to the projection on purpose: the agent-facing contract is the JSON shape, and a
// caller should not be able to depend on a Swift type that may gain or lose a field between
// milestones. Keys are snake_case to match the MCP tool arguments.

/// The size of the viewport a read measured against, **once per result**.
///
/// Shared by the element-list payload and the outline payload — which is why it is not `private` like
/// its neighbours: it is one fact in one shape, and two spellings of a rect is how the two would drift.
/// Only the **space** differs, and each payload's doc comment says which one it is in (content-view
/// points for the element list, CSS pixels for the outline).
struct ViewportPayload: Encodable {
    var width: Double
    var height: Double

    init(_ viewport: EngineViewport) {
        width = viewport.width
        height = viewport.height
    }
}

private struct WindowsPayload: Encodable {
    var windows: [WindowPayload]
    var count: Int
}

/// One pane's place in a space's split: its identity and the weight it owns.
///
/// **Provenance, because it is not obvious in a payload that also carries a page's title:** this is
/// **browser state**, entirely ours. A pane's `id` names a slot *we* made to lay out a space, and
/// `share` is the proportion of the window *we* divided — neither is a value a page can write. That
/// is why these fields may ride inside `list_windows`, whose provenance is `pageContent` *because of
/// the active tab's title*: the arrangement and shares do not raise that claim, and a payload that
/// carries both is still worst-field-labelled by the title. A tab's title is the page's; a pane's
/// share is not, and this comment is where the distinction is kept rather than folded.
///
/// The same shape is used in `list_windows`, `get_active_context` and `list_spaces`, so one struct
/// is what keeps the three from spelling the fields differently — the synthesised coding keys are
/// the wire contract for all three.
private struct PaneSharePayload: Encodable {
    var id: String
    /// The item this pane renders. Geometry without content was the reason "look at that pane" had no
    /// meaning: a pane id alone cannot be joined to a tab without guessing.
    var itemID: String
    /// How wide this pane renders its page (`contain`, `1024`, `1280`, `1440`). Per pane, not per space,
    /// because putting a fixed-width pane beside a contained one is the whole feature.
    var widthMode: String
    /// The custom viewport width that overrides the preset, **absent** when the preset governs —
    /// the same nil-is-absent rule `share` follows below, and for the same reason: a missing key
    /// must not read as a zero-width override. Carried at all so an agent reading the structure
    /// learns the width the pane actually renders, which `width_mode` alone can no longer say.
    var widthPx: Int?
    /// The pane's persisted weight, or **absent** for an equal share.
    ///
    /// Absent rather than `0.0`, and the difference is the whole reason the field is optional: `nil`
    /// means "divide equally" (`ContentPane.share`), and reporting that as `0.0` would tell an agent
    /// the person had dragged the pane down to nothing when they had not touched it. The synthesised
    /// `Encodable` omits a `nil`, so "equal" is representable and is not a lie — the same convention
    /// an absent `lang` or `url` already uses.
    var share: Double?

    enum CodingKeys: String, CodingKey {
        case id, share
        case itemID = "item_id"
        case widthMode = "width_mode"
        case widthPx = "width_px"
    }
}

private struct PaneLayoutProjection {
    var layout: PaneLayoutPayload?
    /// Present only when the additive tree exceeded its wire budget; legacy pane IDs still follow.
    var truncated: Bool?
}

/// Explicit wire keys keep persisted enum encoding separate from the public read-only contract.
private indirect enum PaneLayoutPayload: Encodable {
    case pane(String)
    case split(id: String, arrangement: String, fraction: Double, first: PaneLayoutPayload, second: PaneLayoutPayload)

    private enum CodingKeys: String, CodingKey {
        case kind, id, arrangement, fraction, first, second
        case paneID = "pane_id"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let paneID):
            try container.encode("pane", forKey: .kind)
            try container.encode(paneID, forKey: .paneID)
        case .split(let id, let arrangement, let fraction, let first, let second):
            try container.encode("split", forKey: .kind)
            try container.encode(id, forKey: .id)
            try container.encode(arrangement, forKey: .arrangement)
            try container.encode(fraction, forKey: .fraction)
            try container.encode(first, forKey: .first)
            try container.encode(second, forKey: .second)
        }
    }
}

private struct WindowPayload: Encodable {
    var id: String
    var mode: String
    var title: String
    var activeSpaceID: String?
    var activePaneID: String?
    var spaceCount: Int
    var paneCount: Int
    /// How the window's active space lays its panes out — `"row"` or `"column"`. Absent when the
    /// window has no space at all, the same shape an absent `active_space_id` has.
    var arrangement: String?
    /// The active space's panes, in layout order. See ``PaneSharePayload``.
    var panes: [PaneSharePayload]
    var paneLayout: PaneLayoutPayload?
    var paneLayoutTruncated: Bool?
    var expandedPaneID: String?

    enum CodingKeys: String, CodingKey {
        case id, mode, title, arrangement, panes
        case activeSpaceID = "active_space_id"
        case activePaneID = "active_pane_id"
        case spaceCount = "space_count"
        case paneCount = "pane_count"
        case paneLayout = "pane_layout"
        case paneLayoutTruncated = "pane_layout_truncated"
        case expandedPaneID = "expanded_pane_id"
    }
}

private struct SpacesPayload: Encodable {
    var spaces: [SpacePayload]
    var count: Int
}

private struct SpacePayload: Encodable {
    var id: String
    var title: String
    var profileID: String
    var windowID: String
    var isActive: Bool
    var counts: TierCounts
    var itemCount: Int
    /// How this space lays its panes out — `"row"` (side by side) or `"column"` (stacked). A space
    /// always has one, so this is never absent; the v3 format had no arrangement and every migration
    /// lands on `"row"` (`Space.arrangement`).
    var arrangement: String
    /// How many panes the space shows. The pane structure of a space nothing is displaying — the
    /// agent's own space, most importantly — is still browser state and is still described.
    var paneCount: Int
    /// This space's panes, in layout order. See ``PaneSharePayload``.
    var panes: [PaneSharePayload]
    var paneLayout: PaneLayoutPayload?
    var paneLayoutTruncated: Bool?
    var expandedPaneID: String?

    enum CodingKeys: String, CodingKey {
        case id, title, counts, arrangement, panes
        case profileID = "profile_id"
        case windowID = "window_id"
        case isActive = "is_active"
        case itemCount = "item_count"
        case paneCount = "pane_count"
        case paneLayout = "pane_layout"
        case paneLayoutTruncated = "pane_layout_truncated"
        case expandedPaneID = "expanded_pane_id"
    }
}

private struct TierCounts: Encodable {
    var topApps: Int
    var pinned: Int
    var unpinned: Int

    enum CodingKeys: String, CodingKey {
        case pinned, unpinned
        case topApps = "top_apps"
    }
}

private struct TabsPayload: Encodable {
    var tabs: [ItemPayload]
    var count: Int
}

private struct TabEnvelope: Encodable {
    var tab: ItemPayload
    var live: LiveTabPayload?
}

/// The engine-observed half of a tab. Only present when the tab has a live browser, so a caller can
/// tell "not measured" from "not loading".
private struct LiveTabPayload: Encodable {
    var isLoading: Bool
    var canGoBack: Bool
    var canGoForward: Bool
    var progress: Double
    var zoomFactor: Double?
    var isMuted: Bool
    var failure: FailurePayload?
    /// When the last page read timed out, as ISO-8601. `nil` means no read has failed on this tab.
    var lastPageReadTimedOutAt: String?
    /// Convenience: whether `last_page_read_timed_out_at` is set. A page can report `is_loading: false`
    /// and still be unresponsive; this is the field that says so.
    var unresponsive: Bool

    init(_ observation: AgentTabObservation) {
        isLoading = observation.isLoading
        canGoBack = observation.canGoBack
        canGoForward = observation.canGoForward
        progress = observation.progress
        zoomFactor = observation.zoomFactor
        isMuted = observation.isMuted
        failure = observation.failure.map(FailurePayload.init)
        lastPageReadTimedOutAt = observation.lastPageReadTimedOutAt.map(BrowserSnapshot.iso8601)
        unresponsive = observation.lastPageReadTimedOutAt != nil
    }

    enum CodingKeys: String, CodingKey {
        case progress, failure, unresponsive
        case isLoading = "is_loading"
        case canGoBack = "can_go_back"
        case canGoForward = "can_go_forward"
        case zoomFactor = "zoom_factor"
        case isMuted = "is_muted"
        case lastPageReadTimedOutAt = "last_page_read_timed_out_at"
    }
}

private struct FailurePayload: Encodable {
    var code: Int
    var message: String
    var url: String

    init(_ failure: EngineLoadFailure) {
        code = failure.code
        message = failure.message
        url = failure.url
    }
}

private struct NavigationCommandPayload: Encodable {
    var tabID: String
    var action: String
    var isLoading: Bool
    var canGoBack: Bool
    var canGoForward: Bool

    enum CodingKeys: String, CodingKey {
        case action
        case tabID = "tab_id"
        case isLoading = "is_loading"
        case canGoBack = "can_go_back"
        case canGoForward = "can_go_forward"
    }
}

private struct ZoomPayload: Encodable {
    var level: Double
    var zoomFactor: Double?

    enum CodingKeys: String, CodingKey {
        case level
        case zoomFactor = "zoom_factor"
    }
}

private struct PaneWidthPayload: Encodable {
    var tabID: String
    var paneID: String
    var widthMode: String
    /// The custom viewport width actually stored, **absent** when the preset governs — the same
    /// nil-is-absent rule `PaneSharePayload.share` follows, and for the same reason: a missing key
    /// means "the preset governs", and a zero would read as a width.
    var widthPx: Int?

    enum CodingKeys: String, CodingKey {
        case tabID = "tab_id"
        case paneID = "pane_id"
        case widthMode = "width_mode"
        case widthPx = "width_px"
    }
}

/// One sidebar entry. `id` is the entry's own identity; `tab_id` is the live page handle when one
/// exists. Both are stable and either addresses ``BrowserSnapshot/tab(_:itemID:)``.
private struct ItemPayload: Encodable {
    var id: String
    var tabID: String?
    var kind: String
    var title: String
    var url: String?
    var tier: String
    var windowID: String
    var spaceID: String
    var profileID: String
    var isArchived: Bool
    var authority: TabAuthoritySnapshot?

    enum CodingKeys: String, CodingKey {
        case id, kind, title, url, tier, authority
        case tabID = "tab_id"
        case windowID = "window_id"
        case spaceID = "space_id"
        case profileID = "profile_id"
        case isArchived = "is_archived"
    }
}

private struct ActiveContextPayload: Encodable {
    var windowID: String
    var found: Bool
    var windowMode: String?
    var spaceID: String?
    var spaceTitle: String?
    var paneID: String?
    var tab: ItemPayload?
    /// How the active space lays its panes out — `"row"` or `"column"`. Structure, so it stays even
    /// when the active entry is withheld from another profile's session (SR-7).
    var arrangement: String?
    /// The active space's panes, in layout order — the structure an agent needs to know it is looking
    /// at a vertical split rather than a horizontal one. See ``PaneSharePayload``.
    var panes: [PaneSharePayload]
    var paneLayout: PaneLayoutPayload?
    var paneLayoutTruncated: Bool?
    var expandedPaneID: String?

    enum CodingKeys: String, CodingKey {
        case found, tab, arrangement, panes
        case windowID = "window_id"
        case windowMode = "window_mode"
        case spaceID = "space_id"
        case spaceTitle = "space_title"
        case paneID = "pane_id"
        case paneLayout = "pane_layout"
        case paneLayoutTruncated = "pane_layout_truncated"
        case expandedPaneID = "expanded_pane_id"
    }
}

private struct ProfilesPayload: Encodable {
    var profiles: [ProfilePayload]
    var count: Int
}

private struct ProfilePayload: Encodable {
    var id: String
    var name: String
    var isIncognito: Bool
    var isAgentProfile: Bool
    var isDefault: Bool

    enum CodingKeys: String, CodingKey {
        case id, name
        case isIncognito = "is_incognito"
        case isAgentProfile = "is_agent_profile"
        case isDefault = "is_default"
    }
}

private struct HistoryPayload: Encodable {
    var entries: [HistoryEntryPayload]
    var count: Int
    var query: String?
}

private struct HistoryEntryPayload: Encodable {
    var url: String
    var title: String
    var visitedAt: String
    var visitCount: Int

    enum CodingKeys: String, CodingKey {
        case url, title
        case visitedAt = "visited_at"
        case visitCount = "visit_count"
    }
}

private struct DownloadsPayload: Encodable {
    var downloads: [DownloadPayload]
    var count: Int
}

private struct DownloadPayload: Encodable {
    var id: String
    var fileName: String
    var sourceURL: String?
    var destination: String?
    var receivedBytes: Int64
    var totalBytes: Int64
    var state: String
    var startedAt: String
    var fractionCompleted: Double?
    var isActive: Bool

    enum CodingKeys: String, CodingKey {
        case id, destination, state
        case fileName = "file_name"
        case sourceURL = "source_url"
        case receivedBytes = "received_bytes"
        case totalBytes = "total_bytes"
        case startedAt = "started_at"
        case fractionCompleted = "fraction_completed"
        case isActive = "is_active"
    }
}

private struct CapabilitiesPayload: Encodable {
    var server: String
    var readOnly: Bool
    /// The grant's capability raw values, sorted, so a caller sees exactly what it holds rather
    /// than inferring it from the tool list.
    var capabilities: [String]
    var tools: [CapabilityPayload]
    var toolCount: Int
    var unmediatedDevtools: CDPAttachmentSnapshot.UnmediatedDevtools

    enum CodingKeys: String, CodingKey {
        case server, capabilities, tools
        case readOnly = "read_only"
        case toolCount = "tool_count"
        case unmediatedDevtools = "unmediated_devtools"
    }
}

private struct CapabilityPayload: Encodable {
    var name: String
    var returnsPageContent: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case returnsPageContent = "returns_page_content"
    }
}
