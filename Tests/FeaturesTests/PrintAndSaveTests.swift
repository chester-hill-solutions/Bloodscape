import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Print and page export are engine verbs, not controller state. The fake records the call, so these
/// tests prove the command reached the tab rather than only that a menu item stopped being disabled.
@MainActor
@Suite("Print and page export")
struct PrintAndSaveTests {

    private struct Harness {
        let controller: BrowserController
        let tab: FakeEngineTab
        let itemID: SidebarItemID
        let root: URL
    }

    private func make() throws -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-print-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let profile = Profile(name: "Personal")
        let item = SidebarItem(content: .tab(.init(url: URL(string: "https://example.com"))))
        let space = Space(
            title: "Personal",
            profileID: profile.id,
            unpinned: [item],
            content: [.init(itemID: item.id)]
        )
        let window = Window(spaces: [space], activeSpaceID: space.id)
        let controller = BrowserController(
            engine: FakeEngine(),
            workspace: .init(profiles: [profile], windows: [window]),
            windowID: window.id,
            settings: SettingsStore(fileURL: root.appendingPathComponent("settings.json"))
        )

        let tab = try #require(controller.ensureTab(for: item.id) as? FakeEngineTab)
        return Harness(controller: controller, tab: tab, itemID: item.id, root: root)
    }

    @Test("Print reaches the active tab's engine")
    func printReachesTheEngine() throws {
        let h = try make()
        defer { try? FileManager.default.removeItem(at: h.root) }

        h.controller.perform(CommandID("cmd.print"))

        #expect(h.tab.calls.contains(.printPage))
    }

    @Test("Save Page as PDF hands the chosen destination to the engine")
    func saveReachesTheEngine() async throws {
        let h = try make()
        defer { try? FileManager.default.removeItem(at: h.root) }
        let url = h.root.appendingPathComponent("page.pdf")

        let saved = await h.controller.savePageAsPDF(itemID: h.itemID, to: url)

        #expect(saved)
        #expect(h.tab.calls.contains(.printToPDF(url)))
    }

    @Test("A failed PDF write is reported rather than claimed as success")
    func failedSaveIsReported() async throws {
        let h = try make()
        defer { try? FileManager.default.removeItem(at: h.root) }
        h.tab.printToPDFResult = false

        let saved = await h.controller.savePageAsPDF(
            itemID: h.itemID,
            to: h.root.appendingPathComponent("page.pdf")
        )

        #expect(!saved)
    }

    @Test("Print and Save are no longer advertised as unbuilt")
    func commandsLeaveTheUnimplementedSet() {
        #expect(!CommandCatalog.isUnimplemented(CommandID("cmd.print")))
        #expect(!CommandCatalog.isUnimplemented(CommandID("cmd.savePageAs")))
    }
}
