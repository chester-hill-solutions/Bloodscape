import AppKit
import BaseKit
import EngineBridge
@testable import Features
import Foundation
import Testing

@MainActor
@Suite("Agent handoffs — the controller reports committed transitions")
struct AgentHandoffEmissionTests {
    private final class SurfaceSpy: AgentHandoffSending {
        var handoffs: [AgentHandoff] = []
        func handoffOccurred(_ handoff: AgentHandoff) { handoffs.append(handoff) }
    }

    private func makeController() -> (BrowserController, SurfaceSpy, SidebarItemID, SidebarItemID) {
        let userProfile = Profile(name: "Personal")
        let agentProfile = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        let userTab = SidebarItem(content: .tab(TabContent(url: URL(string: "https://shared.example/form"))))
        let agentTab = SidebarItem(content: .tab(TabContent(url: URL(string: "https://agent.example/"))))
        let personal = Space(title: "Personal", profileID: userProfile.id,
            unpinned: [userTab], content: [ContentPane(itemID: userTab.id)])
        let agent = Space(title: "Agent", profileID: agentProfile.id,
            unpinned: [agentTab], content: [ContentPane(itemID: agentTab.id)])
        let window = Window(spaces: [personal, agent], activeSpaceID: personal.id)
        let workspace = Workspace(profiles: [userProfile, agentProfile], windows: [window])
        let controller = BrowserController(engine: FakeEngine(), workspace: workspace, windowID: window.id)
        _ = controller.makeTab(for: userTab.id, in: NSView(), bounds: .zero)
        _ = controller.makeTab(for: agentTab.id, in: NSView(), bounds: .zero)
        controller.select(item: userTab.id)
        let surface = SurfaceSpy()
        controller.agentHandoffSender = surface
        controller.agentActivity.agentDidOpenSession(.init(id: "session-a", name: "A", profileID: agentProfile.id))
        return (controller, surface, userTab.id, agentTab.id)
    }

    @Test("only successful, changed handoffs emit to their assigned live session")
    func successfulTransitionsOnly() throws {
        let (controller, surface, userTab, agentTab) = makeController()

        controller.shareTab(userTab, with: "unknown-session", goal: "ignored")
        controller.resumeSharedTab(userTab)
        controller.stopSharingTab(userTab)
        #expect(surface.handoffs.isEmpty, "failed or no-op actions cannot notify a fallback session")

        controller.shareTab(userTab, with: "session-a", goal: "Prepare the page")
        #expect(surface.handoffs.map(\.kind) == [.shared])
        #expect(surface.handoffs[0].targetSessionID == "session-a")
        #expect(surface.handoffs[0].tabID == userTab)
        #expect(controller.agentCooperationSnapshot(sessionID: "session-a").tabs?[userTab.rawValue]?.canWrite == false,
                "a notice does not bypass the fresh-read requirement")

        controller.takeOverTab(userTab)
        controller.takeOverTab(userTab)
        #expect(surface.handoffs.map(\.kind) == [.shared, .takenOver], "repeated takeover is a no-op")
        #expect(controller.agentCooperationSnapshot(sessionID: "session-a").tabs?[userTab.rawValue]?.canRead == false)

        controller.resumeSharedTab(userTab)
        #expect(surface.handoffs.map(\.kind) == [.shared, .takenOver, .resumed])
        #expect(controller.agentCooperationSnapshot(sessionID: "session-a").tabs?[userTab.rawValue]?.canWrite == false,
                "resuming still requires a fresh read")
        controller.stopSharingTab(userTab)
        controller.stopSharingTab(userTab)
        #expect(surface.handoffs.map(\.kind) == [.shared, .takenOver, .resumed, .revoked],
                "revoke is emitted once and only when a share existed")

        controller.agentAttributeTab(agentTab, toSession: "session-a")
        controller.takeOverTab(agentTab)
        controller.handAgentTabBack(agentTab)
        #expect(surface.handoffs.map(\.kind) == [
            .shared, .takenOver, .resumed, .revoked, .takenOver, .returned,
        ])
        #expect(surface.handoffs.suffix(2).allSatisfy { $0.targetSessionID == "session-a" })
    }
}
