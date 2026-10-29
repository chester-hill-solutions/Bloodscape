import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@testable import Features

/// Closing a window is not closing a tab. With another window it removes only that window and
/// archives its tabs; as the last window it asks the app to quit instead of stranding it windowless.
@MainActor
@Suite("Close window")
struct WindowCloseTests {

    private func makeController(twoWindows: Bool) -> (BrowserController, EngineProfileID) {
        let profile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: profile)
        if twoWindows {
            let second = Window(spaces: [Space(title: "Second", profileID: profile)])
            workspace.windows.append(second)
        }
        let controller = BrowserController(
            engine: FakeEngine(),
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        return (controller, profile)
    }

    @Test("with another window, only this window closes and its tabs are archived")
    func closesOneWindow() throws {
        let (controller, _) = makeController(twoWindows: true)
        let closingID = controller.windowID
        let original = try #require(controller.workspace.windows.first { $0.id == closingID })
        let tabs = original.allItems.map(\.id)
        var terminated = false

        let outcome = controller.closeWindow(terminate: { terminated = true })

        #expect(outcome == .closed(closingID))
        #expect(terminated == false)
        #expect(controller.workspace.windows.count == 1)
        #expect(controller.workspace.windows.first?.id != closingID)
        #expect(Set(controller.workspace.archive.map(\.id)) == Set(tabs))
    }

    @Test("as the last window, close asks the app to quit and leaves the session intact")
    func lastWindowQuits() throws {
        let (controller, _) = makeController(twoWindows: false)
        let before = controller.workspace
        var terminated = false

        let outcome = controller.closeWindow(terminate: { terminated = true })

        #expect(outcome == .quitRequested)
        #expect(terminated == true)
        #expect(controller.workspace.windows.count == before.windows.count,
                "quitting does not erase the session that will be restored")
        #expect(controller.workspace.archive.isEmpty,
                "a window close is not a tab archive")
    }

    @Test("a private space's tabs are not archived when its window closes")
    func privateTabsDoNotReachTheArchive() throws {
        let profile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: profile)
        let privateProfile = Profile(name: "Private", isIncognito: true)
        workspace.profiles.append(privateProfile)
        let privateItem = SidebarItem(content: .tab(TabContent(url: URL(string: "https://private.example/")!)))
        workspace.windows[0].spaces.append(
            Space(title: "Private", profileID: privateProfile.id, unpinned: [privateItem])
        )
        workspace.windows.append(Window(spaces: [Space(title: "Second", profileID: profile)]))
        let controller = BrowserController(
            engine: FakeEngine(),
            workspace: workspace,
            windowID: workspace.windows[0].id
        )

        _ = controller.closeWindow(terminate: {})
        #expect(controller.workspace.archive.contains { $0.id == privateItem.id } == false)
        #expect(controller.workspace.archive.contains { $0.item.url?.absoluteString.contains("private.example") == true } == false)
    }
}
