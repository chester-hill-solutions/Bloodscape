import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The first-run card is a state, not a tour. These tests pin the state that shows it, the action
/// that dismisses it, and the fact that dismissal survives a relaunch.
@MainActor
@Suite("First run")
struct FirstRunTests {

    private func make(url: String = "about:blank") throws -> (BrowserController, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-first-run-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let profile = Profile(name: "Personal")
        let item = SidebarItem(content: .tab(.init(url: URL(string: url))))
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
        return (controller, root)
    }

    @Test("A blank workspace with no history shows the card")
    func blankWorkspaceShowsCard() throws {
        let (controller, root) = try make()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(controller.shouldShowFirstRun)
    }

    @Test("A page that is not blank does not show the card")
    func realPageHidesCard() throws {
        let (controller, root) = try make(url: "https://example.com")
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(!controller.shouldShowFirstRun)
    }

    @Test("Dismissal persists to settings")
    func dismissalPersists() throws {
        let (controller, root) = try make()
        defer { try? FileManager.default.removeItem(at: root) }

        controller.dismissFirstRun()

        #expect(!controller.shouldShowFirstRun)
        #expect(SettingsStore.load(from: root.appendingPathComponent("settings.json")).settings.hasSeenWelcome,
                "a dismissed card that returns on relaunch is a tour, not a first-run explanation")
    }

    @Test("Set up an agent opens the Agent section's setup and dismisses the card")
    func setupActionOpensTheAgentSection() throws {
        let (controller, root) = try make()
        defer { try? FileManager.default.removeItem(at: root) }

        controller.beginAgentSetup()

        #expect(controller.isSidebarVisible)
        #expect(controller.isCooperationPresented)
        #expect(controller.isAgentSetupExpanded)
        #expect(!controller.shouldShowFirstRun)
    }
}
