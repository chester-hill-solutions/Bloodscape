import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The person's side of agent feedback: the recorder writes to the shared store, the panel opens on a
/// command, and a report removed in one window is gone in the other.
@MainActor @Suite("Agent feedback in the browser")
struct AgentFeedbackControllerTests {
    private func harness(shared: SharedFeedback? = nil) -> (BrowserController, EngineProfileID) {
        let personal = Profile(name: "Personal")
        let item = SidebarItem(content: .tab(.init(url: URL(string: "https://example.com/"))))
        let space = Space(title: "Reading", profileID: personal.id, unpinned: [item],
            content: [ContentPane(itemID: item.id)])
        let window = Window(spaces: [space], activeSpaceID: space.id)
        let controller = BrowserController(
            engine: FakeEngine(),
            workspace: .init(profiles: [personal], windows: [window]),
            windowID: window.id,
            sharedFeedback: shared
        )
        return (controller, personal.id)
    }

    @Test("a report recorded through the seam lands in the store and the panel")
    func recordsAndShows() throws {
        let (controller, profile) = harness()
        let entry = try controller.agentRecordFeedback(
            sessionID: "as_1", profileID: profile, area: .tooling, severity: .friction,
            message: "Two tools disagree about the same cursor", tool: "get_page_text",
            suggestion: "Share one cursor type", environment: nil
        )
        #expect(controller.feedback.entries.first?.id == entry.id)
        #expect(controller.feedback.entries.first?.area == .tooling)

        controller.perform(CommandID("cmd.viewAgentFeedback"))
        #expect(controller.isAgentFeedbackPresented)
        #expect(controller.agentFeedbackResults.map(\.id) == [entry.id])

        controller.removeAgentFeedback(entry)
        #expect(controller.feedback.entries.isEmpty)
    }

    @Test("the panel query filters the list")
    func queryFilters() throws {
        let (controller, profile) = harness()
        _ = try controller.agentRecordFeedback(
            sessionID: "as_1", profileID: profile, area: .mcp, severity: .blocker,
            message: "Cursor jumps", tool: nil, suggestion: nil, environment: nil
        )
        _ = try controller.agentRecordFeedback(
            sessionID: "as_1", profileID: profile, area: .docs, severity: .suggestion,
            message: "Explain capabilities", tool: nil, suggestion: nil, environment: nil
        )
        controller.agentFeedbackQuery = "cursor"
        #expect(controller.agentFeedbackResults.count == 1)
        #expect(controller.agentFeedbackResults.first?.area == .mcp)
    }

    @Test("two windows share one feedback log")
    func sharedAcrossWindows() throws {
        let shared = SharedFeedback(AgentFeedbackStore(fileURL: URL(fileURLWithPath: "/dev/null")))
        let (first, profile) = harness(shared: shared)
        let (second, _) = harness(shared: shared)

        _ = try first.agentRecordFeedback(
            sessionID: "as_1", profileID: profile, area: .browser, severity: .suggestion,
            message: "Make the star bigger", tool: nil, suggestion: nil, environment: nil
        )
        #expect(second.feedback.entries.map(\.message) == ["Make the star bigger"])
        second.clearAgentFeedback()
        #expect(first.feedback.entries.isEmpty)
    }
}
