import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@testable import Features

/// `#8`: one authority value per tab, and every reader answers from it.
///
/// The audit found five sources and four readers that disagreed about the same tab. These tests pin
/// the transitions by name and, for each settled state, assert that the label, the driven flag, the
/// `get_cooperation` snapshot and the enforcement all say the same thing.
@MainActor
@Suite("One authority value per tab")
struct TabAuthorityTests {

    private struct Harness {
        var controller: BrowserController
        var userTab: SidebarItemID
        var agentTab: SidebarItemID
        var userProfile: Profile
        var agentProfile: Profile
    }

    private func makeHarness() -> Harness {
        let userProfile = Profile(name: "Personal")
        let agentProfile = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        let userTab = SidebarItem(content: .tab(TabContent(url: URL(string: "https://shared.example/form"))))
        let agentTab = SidebarItem(content: .tab(TabContent(url: URL(string: "https://agent.example/"))))
        let personal = Space(title: "Personal", profileID: userProfile.id,
                             unpinned: [userTab], content: [ContentPane(itemID: userTab.id)])
        let agent = Space(title: "Agent", profileID: agentProfile.id, unpinned: [agentTab],
                          content: [ContentPane(itemID: agentTab.id)])
        let window = Window(spaces: [personal, agent], activeSpaceID: personal.id)
        let workspace = Workspace(profiles: [userProfile, agentProfile], windows: [window])
        let engine = FakeEngine()
        let controller = BrowserController(engine: engine, workspace: workspace, windowID: window.id)
        controller.agentDidOpenSession(.init(id: "session-a", name: "A", profileID: agentProfile.id))
        controller.agentDidOpenSession(.init(id: "session-b", name: "B", profileID: agentProfile.id))
        _ = controller.makeTab(for: userTab.id, in: NSView(), bounds: .zero)
        _ = controller.makeTab(for: agentTab.id, in: NSView(), bounds: .zero)
        controller.select(item: userTab.id)
        return Harness(controller: controller, userTab: userTab.id, agentTab: agentTab.id,
                       userProfile: userProfile, agentProfile: agentProfile)
    }

    private func snapshotState(_ controller: BrowserController, _ tab: SidebarItemID,
                               session: String = "session-a") -> String? {
        controller.agentCooperationSnapshot(sessionID: session).tabs?[tab.rawValue]?.state.rawValue
    }

    private func authorize(_ controller: BrowserController, _ tab: SidebarItemID,
                           tool: String = "click") throws {
        _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: tool, itemID: tab)
    }

    // MARK: Transitions

    @Test("creates, detaches to the page, and the next write claims it")
    func ownershipAcrossDetach() throws {
        let h = makeHarness()
        h.controller.agentAttributeTab(h.agentTab, toSession: "session-a")
        #expect(h.controller.tabAuthority(for: h.agentTab).state == .agentOwned(sessionID: "session-a"))
        #expect(h.controller.cooperationLabel(for: h.agentTab) == "Agent controls")
        #expect(snapshotState(h.controller, h.agentTab) == "owned")

        h.controller.agentDetachSession(sessionID: "session-a")
        #expect(h.controller.tabAuthority(for: h.agentTab).state == .unclaimed,
                "the page owns the tab after its shell command leaves")
        #expect(h.controller.workspace.item(h.agentTab) != nil, "detach never closes the tab")
        #expect(snapshotState(h.controller, h.agentTab) == "unclaimed")

        // A write by the next session claims it again, and that is the only lazy claim.
        try authorize(h.controller, h.agentTab)
        #expect(h.controller.tabAuthority(for: h.agentTab).state == .agentOwned(sessionID: "session-a"))
    }

    @Test("a kept tab survives an explicit session end")
    func keptSurvivesReclaim() throws {
        let h = makeHarness()
        h.controller.agentAttributeTab(h.agentTab, toSession: "session-a")
        h.controller.keepAgentTab(h.agentTab)
        #expect(h.controller.tabAuthority(for: h.agentTab).state == .kept(sessionID: nil))
        #expect(h.controller.cooperationLabel(for: h.agentTab) == "You control")
        #expect(h.controller.isAgentDriven(h.agentTab) == false)

        h.controller.agentReclaimTabs(sessionID: "session-a")
        #expect(h.controller.workspace.item(h.agentTab) != nil, "a kept tab is never reclaimed")
        #expect(h.controller.tabAuthority(for: h.agentTab).state == .kept(sessionID: nil))
    }

    @Test("takeover, resume and a person's click all move one state, not two sets")
    func takeoverAndHandback() throws {
        let h = makeHarness()
        h.controller.shareTab(h.userTab, with: "session-a", goal: "Prepare the form")
        #expect(h.controller.tabAuthority(for: h.userTab).state == .lent(
            sessionID: "session-a", control: .agent, origin: "https://shared.example:443",
            needsFreshRead: true, handbackNote: ""
        ))
        #expect(h.controller.cooperationLabel(for: h.userTab) == "Agent controls")
        #expect(h.controller.isAgentDriven(h.userTab))
        #expect(snapshotState(h.controller, h.userTab) == "shared")

        h.controller.takeOverTab(h.userTab)
        #expect(h.controller.cooperationLabel(for: h.userTab) == "You control")
        #expect(h.controller.isAgentDriven(h.userTab) == false, "a person-held share is not agent-driven")
        #expect(snapshotState(h.controller, h.userTab) == "person")
        #expect(throws: CooperationError.takenOver) { try authorize(h.controller, h.userTab) }

        h.controller.resumeSharedTab(h.userTab)
        #expect(h.controller.cooperationLabel(for: h.userTab) == "Agent controls")
        #expect(h.controller.isAgentDriven(h.userTab))
        #expect(snapshotState(h.controller, h.userTab) == "shared")
    }

    @Test("a person's click claims an agent tab; handing it back is one unclaimed state with a note")
    func personClaimAndHandback() throws {
        let h = makeHarness()
        h.controller.agentAttributeTab(h.agentTab, toSession: "session-a")
        let owner = h.controller.tabAuthority(for: h.agentTab).sessionID

        h.controller.personInteracted(with: h.agentTab)
        #expect(h.controller.tabAuthority(for: h.agentTab).state == .claimedByPerson(sessionID: owner))
        #expect(h.controller.cooperationLabel(for: h.agentTab) == "You control")
        #expect(h.controller.isAgentDriven(h.agentTab) == false)
        #expect(snapshotState(h.controller, h.agentTab) == "person")
        #expect(throws: CooperationError.takenOver) { try authorize(h.controller, h.agentTab) }

        h.controller.handAgentTabBack(h.agentTab, note: "The form is ready")
        let authority = h.controller.tabAuthority(for: h.agentTab)
        #expect(authority.state == .unclaimed)
        #expect(authority.handbackNote?.sessionID == owner)
        #expect(authority.handbackNote?.text == "The form is ready")
        let wire = h.controller.agentCooperationSnapshot(sessionID: "session-a").tabs?[h.agentTab.rawValue]
        #expect(wire?.handbackNote == "The form is ready")
        #expect(wire?.state == .unclaimed)
    }

    @Test("an explicit session end reclaims owned tabs but never a lent personal tab")
    func reclaimScope() throws {
        let h = makeHarness()
        h.controller.agentAttributeTab(h.agentTab, toSession: "session-a")
        h.controller.shareTab(h.userTab, with: "session-a", goal: "Read the form")

        h.controller.agentReclaimTabs(sessionID: "session-a")
        #expect(h.controller.workspace.item(h.agentTab) == nil, "the agent's own tab is reclaimed")
        #expect(h.controller.workspace.item(h.userTab) != nil,
                "a tab the person never lent is still never closed — and a lent one is theirs")
    }

    @Test("a write by another session is refused; the same state names the owner")
    func foreignSession() throws {
        let h = makeHarness()
        h.controller.agentAttributeTab(h.agentTab, toSession: "session-a")
        #expect(throws: CooperationError.foreignSession) {
            _ = try h.controller.agentAuthorizeOperation(
                sessionID: "session-b", tool: "click", itemID: h.agentTab
            )
        }
    }
}
