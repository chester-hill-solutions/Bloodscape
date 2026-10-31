import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The seam between the browser-task loop and the real controller: one read, one click, one trace —
/// through the same agent page verbs the MCP surface uses, so scope and audit are not re-implemented.
@MainActor
@Suite("Browser task page adapter")
struct BrowserTaskPageTests {

    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var agentTab: SidebarItemID
        /// A tab in the person's own space, which the agent may not touch.
        var personalTab: SidebarItemID
    }

    private func makeController() -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )

        let agentTab = SidebarItem(content: .tab(TabContent(url: nil)))
        let space = Space(
            title: "Agent",
            profileID: agentProfile,
            unpinned: [agentTab],
            content: [ContentPane(itemID: agentTab.id)]
        )
        workspace.windows[0].spaces.append(space)
        workspace.windows[0].activeSpaceID = space.id

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        let personalTab = workspace.windows[0].spaces[0].unpinned.first?.id
            ?? workspace.windows[0].spaces[0].content.first?.itemID
        return Harness(
            controller: controller, engine: engine,
            agentTab: agentTab.id, personalTab: personalTab ?? agentTab.id
        )
    }

    private func giveTheTabABrowser(_ harness: Harness) -> FakeEngineTab {
        _ = harness.controller.makeTab(for: harness.agentTab, in: NSView(), bounds: .zero)
        return harness.engine.createdTabs[0]
    }

    actor ScriptedTransport: JevTransport {
        private var responses: [JevResponse]
        private let duringEvaluation: (@MainActor @Sendable () async -> Void)?
        init(_ responses: [JevResponse], duringEvaluation: (@MainActor @Sendable () async -> Void)? = nil) {
            self.responses = responses
            self.duringEvaluation = duringEvaluation
        }
        func evaluate(
            state: String, questions: [String: JevQuestion], model: String
        ) async throws -> JevResponse {
            await duringEvaluation?()
            guard !responses.isEmpty else { throw JevError.invalidResponse("script exhausted") }
            return responses.removeFirst()
        }
    }

    private func answer(_ choice: String, goal: Double = 0) -> JevResponse {
        JevResponse(model: "test", answers: [
            "next": .choice(choice, confidence: 0.9, probabilities: [choice: 0.9]),
            "goal": .noul(goal),
            "stuck": .noul(0),
        ])
    }

    @Test("a read through the adapter carries the page's text and addressable elements")
    func observeReadsThroughTheAgentVerbs() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.pageText = "Docs for the thing."
        tab.elementHandles = EngineElementHandles(
            elements: [.init(handle: "eh_1", role: "link", text: "Docs",
                             box: .init(x: 0, y: 0, width: 10, height: 10))],
            isTruncated: false
        )

        let observation = try await TabBrowserTaskPage(
            controller: harness.controller, itemID: harness.agentTab
        ).observe()

        #expect(observation.excerpt == "Docs for the thing.")
        #expect(observation.elements == [BrowserTaskElement(id: "eh_1", role: "link", text: "Docs")])
    }

    @Test("a full run clicks through the controller and records the trace")
    func runDrivesThePage() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.pageText = "Docs for the thing."
        tab.elementHandles = EngineElementHandles(
            elements: [.init(handle: "eh_1", role: "link", text: "Docs",
                             box: .init(x: 0, y: 0, width: 10, height: 10))],
            isTruncated: false
        )
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "link", box: .init(x: 0, y: 0, width: 10, height: 10)),
        ]

        let transport = ScriptedTransport([answer("eh_1"), answer("done")])
        let result = await harness.controller.runBrowserTask(
            "open the docs", on: harness.agentTab, transport: transport
        )

        #expect(result.status == .done)
        #expect(result.steps.map(\.action) == [.click(elementID: "eh_1")])
        #expect(harness.controller.isAgentWorkPresented, "the panel opens so the run can be watched")
        #expect(harness.controller.browserTaskTrace?.result?.status == .done)
        #expect(harness.controller.browserTaskTrace?.steps.count == 1)
        #expect(harness.controller.isBrowserTaskRunning == false)

        harness.controller.dismissBrowserTaskTrace()
        #expect(harness.controller.browserTaskTrace == nil)
        let clicks = tab.calls.compactMap { call -> EnginePoint? in
            if case .sendClick(let point, _) = call { return point }
            return nil
        }
        #expect(clicks.count == 1, "the click reached the engine exactly once")
    }

    @Test("a tab outside the agent's scope is refused by the existing rule, not a new one")
    func foreignTabIsRefused() async throws {
        let harness = makeController()
        let transport = ScriptedTransport([answer("done")])
        let result = await harness.controller.runBrowserTask(
            "open the docs", on: harness.personalTab, transport: transport
        )

        #expect(result.status == .error)
        #expect(result.detail.contains("Could not read the page"))
    }

    @Test("dismissing a task during evaluation cannot admit another run")
    func liveTraceKeepsTheRunGuard() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.pageText = "Ready."
        tab.elementHandles = EngineElementHandles(elements: [], isTruncated: false)
        let controller = harness.controller
        let itemID = harness.agentTab
        let transport = ScriptedTransport([answer("done")]) {
            controller.dismissBrowserTaskTrace()
            #expect(controller.isBrowserTaskRunning)
            #expect(controller.browserTaskTrace?.task == "first task")
            let second = await controller.runBrowserTask(
                "second task", on: itemID, transport: ScriptedTransport([])
            )
            #expect(second.status == .error)
            #expect(second.detail == "A task is already running.")
            #expect(controller.browserTaskTrace?.task == "first task")
        }
        let result = await controller.runBrowserTask("first task", on: itemID, transport: transport)
        #expect(result.status == .done)
        controller.dismissBrowserTaskTrace()
        #expect(controller.browserTaskTrace == nil)
    }

    @Test("a browser task targets only the active tab with live agent control")
    func taskTargetFollowsTheActiveTabAndAuthority() throws {
        let controller = makeController().controller
        let profile = try #require(controller.workspace.agentProfileID)
        controller.agentDidOpenSession(.init(id: "task-session", name: "Task agent", profileID: profile))
        controller.openTab(url: URL(string: "https://example.com/first"))
        let first = try #require(controller.activeItem?.id)
        controller.shareTab(first, with: "task-session", goal: "First page")
        #expect(controller.browserTaskTargetID == first)

        controller.openTab(url: URL(string: "https://example.com/second"))
        let second = try #require(controller.activeItem?.id)
        #expect(controller.browserTaskTargetID == nil, "Another shared tab is never a fallback target")
        controller.shareTab(second, with: "task-session", goal: "Second page")
        #expect(controller.browserTaskTargetID == second)
        controller.select(item: first)
        #expect(controller.browserTaskTargetID == first)
        controller.takeOverTab(first)
        #expect(controller.browserTaskTargetID == nil)
        controller.resumeSharedTab(first)
        #expect(controller.browserTaskTargetID == first)
        controller.pauseAgents()
        #expect(controller.browserTaskTargetID == nil)
        controller.resumeAgents()
        #expect(controller.browserTaskTargetID == nil, "Resuming global access does not hand a tab back")
        controller.resumeSharedTab(first)
        #expect(controller.browserTaskTargetID == first)
        controller.agentDidCloseSession(id: "task-session")
        #expect(controller.browserTaskTargetID == nil)
    }
}
