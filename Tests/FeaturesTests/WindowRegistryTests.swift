import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@testable import Features

/// WS-E E1 (DEC-5 shape 1): one shared workspace, one controller per window. Each window owns its
/// active space and pane selection; closing one leaves the other; the model persists both.
@MainActor
@Suite("Window registry")
struct WindowRegistryTests {

    private struct Harness {
        var registry: WindowRegistry
        var document: WorkspaceDocument
        var first: BrowserController
        var store: WorkspaceStore
    }

    private func makeHarness() -> Harness {
        let engine = FakeEngine()
        let profile = EngineProfileID.mint()
        let workspace = Workspace.bootstrap(defaultProfileID: profile)
        let document = WorkspaceDocument(workspace)
        let store = WorkspaceStore(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("crab-windows-\(UUID().uuidString).json")
        )
        let registry = WindowRegistry(
            document: document, engine: engine, store: store,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        )
        registry.windowPresenter = { _ in }
        let first = BrowserController(
            engine: engine, document: document, windowID: workspace.windows[0].id,
            store: store,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        )
        registry.register(first)
        return Harness(registry: registry, document: document, first: first, store: store)
    }

    @Test("a new window gets its own empty space in the same profile")
    func newWindowIsIndependent() throws {
        let harness = makeHarness()
        let firstSpace = try #require(harness.first.activeSpace)
        let second = try #require(harness.registry.newWindow())

        #expect(harness.registry.controllers.count == 2)
        #expect(harness.document.workspace.windows.count == 2)
        #expect(second.windowID != harness.first.windowID)
        #expect(second.activeSpace?.id != firstSpace.id)
        #expect(second.activeSpace?.profileID == firstSpace.profileID)
        #expect(second.activeSpace?.isEmpty == true)
    }

    @Test("changing one window's active space leaves the other window's selection alone")
    func activeSpaceIsPerWindow() throws {
        let harness = makeHarness()
        let second = try #require(harness.registry.newWindow())
        let secondSpaceID = try #require(second.activeSpace?.id)

        var workspace = harness.document.workspace
        let firstWindowID = harness.first.windowID
        let extra = Space(title: "Second space", profileID: try #require(harness.document.workspace.defaultProfileID))
        let index = try #require(workspace.windows.firstIndex { $0.id == firstWindowID })
        workspace.windows[index].spaces.append(extra)
        harness.document.workspace = workspace
        harness.first.select(space: extra.id)

        #expect(harness.first.activeSpace?.id == extra.id)
        #expect(second.activeSpace?.id == secondSpaceID)
    }

    @Test("closing one window removes it and leaves the other controller running")
    func closingOneLeavesTheOther() throws {
        let harness = makeHarness()
        let second = try #require(harness.registry.newWindow())
        let secondID = second.windowID
        var terminated = false

        #expect(harness.registry.closeWindow(secondID, terminate: { terminated = true }))

        #expect(terminated == false)
        #expect(harness.registry.controllers[secondID] == nil)
        #expect(harness.registry.controller(for: harness.first.windowID) === harness.first)
        #expect(harness.document.workspace.windows.map(\.id) == [harness.first.windowID])
    }

    @Test("closing the last window asks the app to quit")
    func closingTheLastWindowQuits() throws {
        let harness = makeHarness()
        var terminated = false

        #expect(harness.registry.closeWindow(harness.first.windowID, terminate: { terminated = true }) == false)
        #expect(terminated)
        #expect(harness.document.workspace.windows.count == 1,
                "quitting does not erase the session that will be restored")
    }

    @Test("cmd.newWindow reaches the registry's creator")
    func newWindowCommandIsWired() {
        let harness = makeHarness()
        var calls = 0
        harness.first.windowCreator = { calls += 1 }

        harness.first.perform(CommandID("cmd.newWindow"))

        #expect(calls == 1)
        #expect(CommandCatalog.isUnimplemented(CommandID("cmd.newWindow")) == false)
    }

    @Test("two windows round-trip through the workspace store with their selections")
    func twoWindowsPersist() throws {
        let harness = makeHarness()
        let second = try #require(harness.registry.newWindow())
        let secondSpaceID = try #require(second.activeSpace?.id)
        defer { try? FileManager.default.removeItem(at: harness.store.url) }

        try harness.store.save(harness.document.workspace)
        let restored = try harness.store.load()

        #expect(restored.windows.count == 2)
        #expect(restored.windows.map(\.id) == harness.document.workspace.windows.map(\.id))
        let restoredSecond = try #require(restored.window(second.windowID))
        #expect(restoredSecond.activeSpaceID == secondSpaceID)
    }
}
