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
            engine.profileRequests.map(\.name) == ["Default"],
            "the engine profile is created from the workspace's *name* — the durable key, because it is what names the profile's directory on disk"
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
            engine.profileRequests.map(\.name) == ["Default"],
            "and exactly the workspace's own profile is created, not one per space"
        )
    }

    @Test("a fresh workspace needs no alignment, and gets exactly one engine profile")
    func freshWorkspaceCreatesOneProfile() throws {
        let engine = FakeEngine()
        let controller = makeController(engine: engine, store: nil)

        #expect(engine.profileRequests.count == 1)
        #expect(controller.workspace.profiles.first?.id == controller.workspace.windows.first?.spaces.first?.profileID,
                "a fresh workspace's space and profile must be born agreeing")
    }
}
