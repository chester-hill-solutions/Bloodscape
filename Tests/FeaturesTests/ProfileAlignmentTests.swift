import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// A loaded workspace's profile identities must be re-pointed at the profiles this launch's engine minted.
///
/// This is a regression test for a **silent** bug, and the silence is exactly why it needs one. Profile
/// ids are minted per launch; the workspace persists them; and every lookup that misses returns `nil` —
/// so `makeTab(profile:)` gets no profile, the browser falls back to the global request context, and
/// nothing anywhere fails. Pages load, tabs persist, storage works — and per-profile isolation, which is
/// locked decision 4's entire point, is simply not in force. It was measured three ways before it was
/// believed: CEF logged `Cannot create profile at path …/Profiles/Default`, the profile's own directory
/// stayed empty while the page's `localStorage` landed in the global user-data directory, and the
/// workspace file held an id no live profile had.
@MainActor
@Suite("Profile identity across a relaunch")
struct ProfileAlignmentTests {

    private func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-profile-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name)
    }

    private func makeController(engine: FakeEngine, store: WorkspaceStore?) -> BrowserController {
        BrowserController.make(
            engine: engine,
            store: store,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
    }

    @Test("a stale persisted profile id is re-pointed at a live engine profile, by name")
    func rePointsStaleProfileIdentities() throws {
        // A workspace as a *previous* launch left it: an id this launch's engine has never heard of.
        let staleProfile = EngineProfileID(rawValue: "pf_from-an-older-launch")
        let saved = Workspace.bootstrap(defaultProfileID: staleProfile)
        #expect(saved.profiles.first?.id == staleProfile)
        #expect(saved.windows.first?.spaces.first?.profileID == staleProfile)

        let store = WorkspaceStore(url: temporaryURL("workspace.json"))
        try store.save(saved)

        let engine = FakeEngine()
        let controller = makeController(engine: engine, store: store)

        let live = try #require(controller.workspace.profiles.first?.id)
        #expect(live != staleProfile, "the stale id must not survive the load")
        #expect(
            engine.profileRequests.map(\.name) == ["Default", "Agent"],
            "the workspace's own profile by *name* — the durable key — and then the agent's, which nothing used to create"
        )
        #expect(
            controller.workspace.windows.first?.spaces.first?.profileID == live,
            "the space has to point at the same live profile, or its tabs still fall back to the global context"
        )
    }

    @Test("a space whose profile the workspace does not list is left alone, not guessed at")
    func leavesAnUnknownProfileAlone() throws {
        var saved = Workspace.bootstrap(defaultProfileID: .mint())
        let orphan = EngineProfileID(rawValue: "pf_orphan")
        saved.windows[0].spaces[0].profileID = orphan

        let store = WorkspaceStore(url: temporaryURL("orphan.json"))
        try store.save(saved)

        let engine = FakeEngine()
        let controller = makeController(engine: engine, store: store)

        #expect(
            controller.workspace.windows.first?.spaces.first?.profileID == orphan,
            "a space naming a profile the workspace does not describe is left dangling — inventing an identity for it would be worse than leaving it"
        )
        #expect(
            engine.profileRequests.map(\.name) == ["Default", "Agent"],
            "the workspace's own profile plus the agent's — and not one per space"
        )
    }

    @Test("a fresh workspace gets the user's profile and the agent's, and they are different")
    func freshWorkspaceCreatesBothProfiles() throws {
        let engine = FakeEngine()
        let controller = makeController(engine: engine, store: nil)

        #expect(engine.profileRequests.map(\.name) == ["Default", "Agent"])
        let user = try #require(controller.workspace.windows.first?.spaces.first?.profileID)
        #expect(user == controller.workspace.profiles.first?.id,
                "the user's space points at the user's profile")
        let agent = try #require(controller.workspace.agentProfileID)
        #expect(agent != user, "the agent's profile is its own — that difference is the whole feature")
        #expect(controller.workspace.profiles.first { $0.isAgentProfile }?.isIncognito == true,
                "and it is in-memory, which is the only context configuration measured to work")
    }

    @Test("a tab's browser is created with its own space's profile, not the controller's default")
    func aTabUsesItsSpacesProfile() throws {
        let engine = FakeEngine()
        let controller = makeController(engine: engine, store: nil)
        let agentSpace = try #require(controller.agentSpaceID)
        let agentProfile = try #require(controller.workspace.agentProfileID)

        controller.openTab(url: URL(string: "https://agent.example/"), spaceID: agentSpace)
        let itemID = try #require(controller.workspace.space(agentSpace)?.unpinned.last?.id)
        _ = controller.makeTab(for: itemID, in: NSView(), bounds: .zero)

        let request = try #require(engine.tabRequests.last)
        #expect(request.profileID == agentProfile,
                "the model has carried a profile per space all along and nothing consulted it, so every tab — the agent's included — was created in one context")
    }

    @Test("the agent opens tabs in its own space, and a space belonging to another profile is refused")
    func agentTabsStayInTheAgentSpace() throws {
        let engine = FakeEngine()
        let controller = makeController(engine: engine, store: nil)
        let agentSpace = try #require(controller.agentSpaceID)
        let userSpace = try #require(controller.activeSpace?.id)
        #expect(userSpace != agentSpace)

        let created = try controller.agentOpenTab(url: URL(string: "https://example.com/"), spaceID: nil)
        #expect(controller.workspace.spaceContaining(item: created)?.id == agentSpace,
                "a tab placed in the user's space would be a tab in the user's profile")

        #expect(throws: AgentActionError.foreignSpace(userSpace)) {
            try controller.agentOpenTab(url: nil, spaceID: userSpace)
        }
    }

    /// The workspace is not the only thing that persists a per-launch profile id. History, downloads
    /// and page sessions do too, and nothing re-pointed them: after every relaunch the agent's scoped
    /// reads answered "nothing" while the person's unscoped UI still showed the rows.
    @Test("history, downloads and page sessions are re-pointed at the live profile too")
    func rePointsPersistedRows() throws {
        let stale = EngineProfileID(rawValue: "pf_from-an-older-launch")
        let saved = Workspace.bootstrap(defaultProfileID: stale)
        let workspaceStore = WorkspaceStore(url: temporaryURL("workspace.json"))
        try workspaceStore.save(saved)

        var history = HistoryStore(fileURL: temporaryURL("history.json"))
        history.record(URL(string: "https://example.com/")!, title: "Example", profileID: stale)
        try history.save()

        var downloads = DownloadStore(fileURL: temporaryURL("downloads.json"))
        _ = downloads.begin(
            engineID: 1, fileName: "f.zip",
            sourceURL: URL(string: "https://example.com/f.zip"), destination: nil,
            profileID: stale
        )
        try downloads.save()

        let pageSessions = PageSessionStore(url: temporaryURL("page-sessions.json"))
        let tab = SidebarItemID.mint()
        try pageSessions.save(PageSessionArchive(sessions: [
            PageSession(tabID: tab, profileID: stale)
        ]))

        let engine = FakeEngine()
        let controller = BrowserController.make(
            engine: engine, store: workspaceStore, history: history, downloads: downloads,
            settings: nil, pageSessionStore: pageSessions
        )

        let live = try #require(controller.workspace.defaultProfileID)
        #expect(live != stale)
        #expect(
            controller.history.recent(limit: 10, inProfile: live).count == 1,
            "the agent's scoped history must see the row written last launch"
        )
        #expect(
            controller.downloads.recent(limit: 10, inProfile: live).count == 1,
            "and its scoped downloads must see theirs"
        )
        #expect(
            controller.pageSessionRouter.session(forTab: tab)?.profileID == live,
            "a page session must resolve to the live profile"
        )

        // The rewrite has to be durable: the next launch mints a *different* id, so a row still
        // written with two-launches-ago's id could never be resolved again.
        #expect(try pageSessions.load().sessions.first?.profileID == live)
        #expect(HistoryStore.load(from: history.fileURL).entries.first?.profileID == live)
        #expect(DownloadStore.load(from: downloads.fileURL).items.first?.profileID == live)
    }
}
