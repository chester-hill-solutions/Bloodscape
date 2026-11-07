import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@testable import Features

/// WS-H H5: a tab belongs to its page session, not to the transport that opened it. A disconnect
/// detaches the connection and leaves the tab; the next connection can read it. A person's close
/// still takes the normal archive path.
@MainActor
@Suite("Page-session lifetime")
struct PageSessionLifetimeTests {

    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var tab: SidebarItemID
        var page: PageSession
    }

    private func makeHarness() throws -> Harness {
        let engine = FakeEngine()
        let defaultProfile = EngineProfileID.mint()
        let agentProfileID = engine.makeProfile(name: "Agent", incognito: false)
        var workspace = Workspace.bootstrap(defaultProfileID: defaultProfile)
        workspace.profiles.append(
            Profile(id: agentProfileID, name: "Agent", isIncognito: false, isAgentProfile: true)
        )
        workspace.windows[0].spaces.append(Space(title: "Agent", profileID: agentProfileID))

        let controller = BrowserController(
            engine: engine, workspace: workspace, windowID: workspace.windows[0].id
        )
        controller.agentActivity.agentDidOpenSession(
            AgentSessionInfo(id: "as_a", name: "First", profileID: agentProfileID)
        )
        controller.agentActivity.agentDidOpenSession(
            AgentSessionInfo(id: "as_b", name: "Second", profileID: agentProfileID)
        )

        let tab = try controller.agentOpenTab(url: URL(string: "https://agent.example/work"), spaceID: nil)
        controller.agentAttributeTab(tab, toSession: "as_a")
        let page = try #require(controller.ensurePageSession(for: tab))
        return Harness(controller: controller, engine: engine, tab: tab, page: page)
    }

    private func read(
        _ harness: Harness,
        session: String
    ) async throws -> AgentPageText {
        try await AgentOperationContext.$current.withValue(
            AgentOperationContext(sessionID: session, tool: "get_page_text")
        ) {
            try await harness.controller.agentPageText(
                itemID: harness.tab, maxBytes: 200, timeout: .seconds(1)
            )
        }
    }

    @Test("a later session reads a tab opened by a disconnected session")
    func tabSurvivesDisconnect() async throws {
        let harness = try makeHarness()
        let engineTab = try #require(harness.engine.createdTabs.last)
        engineTab.pageText = "the work survives"

        // While the first transport is attached, a second cannot touch its tab.
        do {
            _ = try await read(harness, session: "as_b")
            Issue.record("expected foreignSession while the first session owns the tab")
        } catch let error as CooperationError {
            #expect(error == .foreignSession)
        }

        harness.controller.agentDetachSession(sessionID: "as_a")

        let text = try await read(harness, session: "as_b")
        #expect(text.text == "the work survives")
    }

    @Test("the page session survives the disconnect and the next session can select it")
    func pageSessionSurvivesDisconnect() throws {
        let harness = try makeHarness()
        _ = try harness.controller.agentSelectPageSession(
            sessionID: "as_a", identifier: harness.tab.rawValue
        )
        harness.controller.agentDetachSession(sessionID: "as_a")
        #expect(harness.controller.agentCurrentPageSession(sessionID: "as_a") == nil)

        let selected = try harness.controller.agentSelectPageSession(
            sessionID: "as_b", identifier: harness.tab.rawValue
        )
        #expect(selected.pageSessionID == harness.page.id)
        #expect(selected.tabID == harness.tab)
    }

    @Test("a person close still archives the tab")
    func personCloseArchives() throws {
        let harness = try makeHarness()
        harness.controller.agentDetachSession(sessionID: "as_a")
        // The person's own tab takes the normal close path; the H5 change touches only the
        // transport-disconnect path, never a close the person asked for.
        harness.controller.openTab(url: URL(string: "https://personal.example/"))
        let personal = try #require(harness.controller.activePane?.itemID)

        harness.controller.perform(CommandID("cmd.archiveTab"), target: personal)

        #expect(harness.controller.workspace.item(personal) == nil)
        #expect(harness.controller.workspace.archive.contains { $0.id == personal })
        #expect(harness.controller.workspace.item(harness.tab) != nil,
                "the agent's detached tab is untouched by the person's close")
    }

    /// The archive bound is a bound, not a failure. Before eviction the 101st session made every
    /// later save throw, and page-chat persistence stopped silently for the rest of the launch.
    @Test("reaching the archive bound evicts the coldest session instead of failing every save")
    func capEvictsRatherThanFailing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-page-cap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = PageSessionStore(url: root.appendingPathComponent("pages.json"))

        let engine = FakeEngine()
        let defaultProfile = EngineProfileID.mint()
        let agentProfileID = engine.makeProfile(name: "Agent", incognito: false)
        var workspace = Workspace.bootstrap(defaultProfileID: defaultProfile)
        workspace.profiles.append(
            Profile(id: agentProfileID, name: "Agent", isIncognito: false, isAgentProfile: true)
        )
        workspace.windows[0].spaces.append(Space(title: "Agent", profileID: agentProfileID))
        let controller = BrowserController(
            engine: engine, workspace: workspace, windowID: workspace.windows[0].id,
            pageSessionStore: store
        )

        let base = Date()
        for index in 0..<(PageSessionArchive.maximumSessions + 1) {
            controller.pageSessionRouter.upsert(PageSession(
                tabID: .mint(), profileID: agentProfileID,
                conversationID: "c\(index)",
                lastActiveAt: base.addingTimeInterval(TimeInterval(index))
            ))
        }

        controller.persistPageSessions()

        #expect(controller.pageSessionError == nil, "the save must not fail at the bound")
        let saved = try store.load()
        #expect(saved.sessions.count == PageSessionArchive.maximumSessions)
        #expect(!saved.sessions.contains { $0.conversationID == "c0" },
                "the coldest session is the one evicted")
        #expect(saved.sessions.contains { $0.conversationID == "c100" },
                "the newest session survives")
    }
}
