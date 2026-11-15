import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Named sessions and per-session spaces (§8, A5): two agents share a profile but not a space.
/// Tabs a session opens land in **its own** named space (the space title is the session's client
/// name); a person-held tab in another session's space is untouchable; and opening into a
/// personal space is still refused (SR-2).
@MainActor
@Suite("Per-session agent spaces")
struct PerSessionSpaceTests {

    private func makeController() -> (BrowserController, FakeEngine) {
        let engine = FakeEngine()
        let controller = BrowserController.make(
            engine: engine,
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
        return (controller, engine)
    }

    private func context(_ controller: BrowserController, session: String) throws -> AgentOperationContext {
        try controller.agentAuthorizeOperation(sessionID: session, tool: "open_tab", itemID: nil)
    }

    @Test("two sessions' tabs land in two different named spaces")
    func tabsLandInPerSessionSpaces() throws {
        let (controller, _) = makeController()
        controller.agentDidOpenSession(.init(id: "as_alpha", name: "claude-code", profileID: EngineProfileID.mint()))
        controller.agentDidOpenSession(.init(id: "as_beta", name: "cursor-agent", profileID: EngineProfileID.mint()))

        let alpha = try context(controller, session: "as_alpha")
        let beta = try context(controller, session: "as_beta")
        let alphaTab = try AgentOperationContext.$current.withValue(alpha) {
            try controller.agentOpenTab(url: URL(string: "https://alpha.example/"), spaceID: nil)
        }
        let betaTab = try AgentOperationContext.$current.withValue(beta) {
            try controller.agentOpenTab(url: URL(string: "https://beta.example/"), spaceID: nil)
        }
        #expect(alphaTab != betaTab)

        let alphaSpace = try #require(controller.workspace.spaceContaining(item: alphaTab))
        let betaSpace = try #require(controller.workspace.spaceContaining(item: betaTab))
        #expect(alphaSpace.id != betaSpace.id, "two sessions never share a space")
        #expect(alphaSpace.title == "claude-code")
        #expect(betaSpace.title == "cursor-agent")
    }

    @Test("a session's tabs still resolve to the agent profile; the person's space is refused")
    func personalSpaceStillRefused() throws {
        let (controller, _) = makeController()
        let userSpace = try #require(controller.activeSpace?.id)
        let alpha = try context(controller, session: "as_alpha")
        #expect(throws: AgentActionError.foreignSpace(userSpace)) {
            try AgentOperationContext.$current.withValue(alpha) {
                try controller.agentOpenTab(url: URL(string: "https://evil.example/"), spaceID: userSpace)
            }
        }
        // An explicit agent-profile space (the shared bootstrap space) opens fine.
        let fallback = try #require(controller.agentSpaceID)
        let tab = try AgentOperationContext.$current.withValue(alpha) {
            try controller.agentOpenTab(url: URL(string: "https://alpha.example/"), spaceID: fallback)
        }
        #expect(controller.workspace.spaceContaining(item: tab)?.profileID == controller.workspace.agentProfileID)
    }

    @Test("a context-less open falls back to the shared agent space")
    func contextlessOpenFallsBack() throws {
        let (controller, _) = makeController()
        let fallback = try #require(controller.agentSpaceID)
        let tab = try controller.agentOpenTab(url: URL(string: "https://fallback.example/"), spaceID: nil)
        #expect(controller.workspace.spaceContaining(item: tab)?.id == fallback)
    }

    @Test("restoring a closed tab goes back into the closing session's space")
    func restoreGoesToOwnSpace() throws {
        let (controller, _) = makeController()
        controller.agentDidOpenSession(.init(id: "as_alpha", name: "claude-code", profileID: EngineProfileID.mint()))
        let alpha = try context(controller, session: "as_alpha")
        let tab = try AgentOperationContext.$current.withValue(alpha) {
            try controller.agentOpenTab(url: URL(string: "https://alpha.example/"), spaceID: nil)
        }
        let alphaSpace = try #require(controller.workspace.spaceContaining(item: tab))

        try AgentOperationContext.$current.withValue(alpha) { try controller.agentCloseTab(itemID: tab) }
        let restored = try AgentOperationContext.$current.withValue(alpha) {
            try controller.agentRestoreLastClosed()
        }
        #expect(restored.itemID == tab)
        #expect(controller.workspace.spaceContaining(item: tab)?.id == alphaSpace.id,
                "a session's tab must resurrect in its own space, not the shared one")
    }

    @Test("bulk close reaches every per-session space, and its space filter narrows within them")
    func bulkCloseAcrossSessionSpaces() throws {
        let (controller, _) = makeController()
        controller.agentDidOpenSession(.init(id: "as_alpha", name: "claude-code", profileID: EngineProfileID.mint()))
        controller.agentDidOpenSession(.init(id: "as_beta", name: "cursor-agent", profileID: EngineProfileID.mint()))
        let alpha = try context(controller, session: "as_alpha")
        let beta = try context(controller, session: "as_beta")
        let alphaTab = try AgentOperationContext.$current.withValue(alpha) {
            try controller.agentOpenTab(url: URL(string: "https://alpha.example/"), spaceID: nil)
        }
        let betaTab = try AgentOperationContext.$current.withValue(beta) {
            try controller.agentOpenTab(url: URL(string: "https://beta.example/"), spaceID: nil)
        }
        // open_tab attributes at the host; a controller-level open is unclaimed until attributed.
        controller.agentAttributeTab(alphaTab, toSession: "as_alpha")
        controller.agentAttributeTab(betaTab, toSession: "as_beta")
        let betaSpace = try #require(controller.workspace.spaceContaining(item: betaTab))
        let alphaSpace = try #require(controller.workspace.spaceContaining(item: alphaTab))

        // Unfiltered bulk close by as_beta: betaTab is its own; alphaTab is another session's and
        // is skipped, never closed.
        let batchContext = try controller.agentAuthorizeOperation(sessionID: "as_beta", tool: "close_tabs", itemID: nil)
        let batch = try AgentOperationContext.$current.withValue(batchContext) {
            try controller.agentCloseTabs(
                filter: AgentTabCloseFilter(urlPrefix: "https://"), limit: 50
            )
        }
        #expect(batch.closed == [betaTab])
        #expect(batch.skipped == [alphaTab])
        #expect(controller.workspace.item(alphaTab) != nil)

        // A space filter narrows to that space: closing alpha's space closes alphaTab and nothing
        // in beta's.
        let alphaContext = try controller.agentAuthorizeOperation(sessionID: "as_alpha", tool: "close_tabs", itemID: nil)
        let scoped = try AgentOperationContext.$current.withValue(alphaContext) {
            try controller.agentCloseTabs(
                filter: AgentTabCloseFilter(urlPrefix: "https://", spaceID: alphaSpace.id), limit: 50
            )
        }
        #expect(scoped.closed == [alphaTab])
        #expect(scoped.skipped.isEmpty)
        #expect(controller.workspace.item(betaTab) == nil, "beta's tab was already closed; no harm done")

        // A filter naming a space outside the agent profile narrows to nothing.
        let userSpace = try #require(controller.activeSpace?.id)
        let none = try AgentOperationContext.$current.withValue(alphaContext) {
            try controller.agentCloseTabs(
                filter: AgentTabCloseFilter(urlPrefix: "https://", spaceID: userSpace), limit: 50
            )
        }
        #expect(none.closed.isEmpty)
        _ = betaSpace
    }
}
