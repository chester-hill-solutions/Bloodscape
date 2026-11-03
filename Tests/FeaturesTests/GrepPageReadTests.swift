import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Searching a page through the controller: what comes back, what reached the engine, and the ways it
/// can fail.
///
/// The engine here is the fake, so this covers the **seam** — which tab may be read, that the literal
/// query, the match bound and the frame all reach the engine, and that the page's own count passes
/// through untouched rather than being recomputed from the list this layer received. The script half
/// (literal matching, context bounding, where the list is cut) is pinned in `CefGrepScriptTests`,
/// against the real script.
///
/// **The tab under test is the agent's own**, exactly as `TableReadTests` does: a read of the
/// bootstrapped user tab is refused (`AgentPageReadError.foreignItem` — `SECURITY-REVIEW.md` SR-2), so
/// the setup builds an agent profile and space and reads a tab in *that*.
@MainActor
@Suite("Searching a page")
struct GrepPageReadTests {

    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var agentSpace: SpaceID
        var agentTab: SidebarItemID
    }

    private func makeController() -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )

        let agentTab = SidebarItem(content: .tab(TabContent(url: nil)))
        let space = Space(title: "Agent", profileID: agentProfile, unpinned: [agentTab])
        workspace.windows[0].spaces.append(space)

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        return Harness(controller: controller, engine: engine, agentSpace: space.id, agentTab: agentTab.id)
    }

    /// Gives the agent's tab a browser, which is the precondition the read requires.
    @discardableResult
    private func giveTheTabABrowser(_ harness: Harness) -> FakeEngineTab {
        _ = harness.controller.makeTab(for: harness.agentTab, in: NSView(), bounds: .zero)
        return harness.engine.createdTabs[0]
    }

    // MARK: The happy path

    @Test("the matches, the page's total and the truncation flag all come back")
    func readsTheMatches() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.grep = EngineGrep(
            matches: [
                EngineGrepMatch(before: "the quick ", match: "brown", after: " fox"),
                EngineGrepMatch(before: "a ", match: "brown", after: " bear"),
            ],
            total: 9,
            isTruncated: true
        )

        let read = try await harness.controller.agentPageGrep(
            itemID: harness.agentTab,
            query: EngineGrepQuery(query: "brown", maxMatches: 2),
            timeout: .seconds(1)
        )

        #expect(read.matches.count == 2)
        #expect(read.matches[0] == EngineGrepMatch(before: "the quick ", match: "brown", after: " fox"))
        #expect(read.total == 9, "the count is the page's, not the list's")
        #expect(read.isTruncated, "a prefix must be reported as one")

        // What the seam asked for: the literal, the bound, and no frame (the top document).
        let asked = try #require(tab.requestedGrepQueries.first)
        #expect(asked.query == "brown")
        #expect(asked.maxMatches == 2)
        #expect(asked.frameID == nil)
        #expect(asked.maxBytes == EngineGrep.bodyByteLimit, "the budget is ours, never a caller's argument")
    }

    /// The search is literal all the way down: what the seam sends is the caller's bytes, unparsed, so
    /// a regex-looking query reaches the page as text and is matched as text there.
    @Test("a regex-looking query is passed through unparsed")
    func regexLookingQueryReachesTheEngineLiterally() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.grep = EngineGrep(matches: [], total: 0, isTruncated: false)

        _ = try await harness.controller.agentPageGrep(
            itemID: harness.agentTab,
            query: EngineGrepQuery(query: "(a+)+$"),
            timeout: .seconds(1)
        )

        #expect(tab.requestedGrepQueries.first?.query == "(a+)+$", "nothing compiled it, escaped it or normalised it")
    }

    @Test("a frame-addressed search carries the frame to the engine")
    func frameAddressedSearch() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.frames = [
            EngineFrame(id: "main", parentID: nil, name: "", url: "http://a.example/", isMain: true),
            EngineFrame(id: "child", parentID: "main", name: "frame", url: "http://a.example/f", isMain: false),
        ]
        tab.grep = EngineGrep(matches: [EngineGrepMatch(before: "", match: "x", after: "")], total: 1, isTruncated: false)

        let read = try await harness.controller.agentPageGrep(
            itemID: harness.agentTab,
            query: EngineGrepQuery(frameID: "child", query: "x"),
            timeout: .seconds(1)
        )

        #expect(read.total == 1)
        #expect(tab.requestedGrepQueries.first?.frameID == "child")
    }

    // MARK: Refusals

    @Test("a frame id that no longer exists is refused, never silently searched at the top")
    func refusesAGoneFrame() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.frames = [EngineFrame(id: "main", parentID: nil, name: "", url: "http://a.example/", isMain: true)]

        await #expect(throws: AgentPageReadError.noSuchFrame("gone")) {
            try await harness.controller.agentPageGrep(
                itemID: harness.agentTab,
                query: EngineGrepQuery(frameID: "gone", query: "x"),
                timeout: .milliseconds(10)
            )
        }
    }

    @Test("a search of a foreign tab is refused, exactly as the other reads are (SR-2)")
    func refusesAForeignTab() async throws {
        let harness = makeController()
        let userSpace = try #require(harness.controller.activeSpace?.id)
        let userTab = try #require(harness.controller.workspace.space(userSpace)?.unpinned.first?.id)

        await #expect(throws: AgentPageReadError.foreignItem(userTab)) {
            try await harness.controller.agentPageGrep(
                itemID: userTab, query: EngineGrepQuery(query: "x"), timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "a foreign refusal must not have touched the engine")
    }

    @Test("a search of a tab with no browser is refused, and does not give it one")
    func refusesATabWithNoBrowser() async throws {
        let harness = makeController()

        await #expect(throws: AgentPageReadError.noBrowser(harness.agentTab)) {
            try await harness.controller.agentPageGrep(
                itemID: harness.agentTab, query: EngineGrepQuery(query: "x"), timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "a read must not bring a browser into existence")
    }

    @Test("a page that never answers is a timeout, not a hang and not an empty result")
    func reportsATimeout() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.stallsReads = true

        await #expect(throws: AgentPageReadError.timedOut(harness.agentTab)) {
            try await harness.controller.agentPageGrep(
                itemID: harness.agentTab, query: EngineGrepQuery(query: "x"), timeout: .milliseconds(10)
            )
        }
    }

    /// A backend that cannot search says so; it must not answer an empty list, which would read as
    /// "this page does not mention it".
    @Test("a backend that cannot search refuses rather than answering an empty list")
    func unsupportedIsRefused() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.grepUnsupported = true

        await #expect(throws: AgentPageReadError.unsupported) {
            try await harness.controller.agentPageGrep(
                itemID: harness.agentTab, query: EngineGrepQuery(query: "x"), timeout: .milliseconds(10)
            )
        }
    }

    /// A page that answers nothing is a timeout: the two are different facts with different repairs, and
    /// `nil` must not be turned into an empty result.
    @Test("no answer at all is a timeout")
    func noAnswerIsATimeout() async throws {
        let harness = makeController()
        _ = giveTheTabABrowser(harness)

        await #expect(throws: AgentPageReadError.timedOut(harness.agentTab)) {
            try await harness.controller.agentPageGrep(
                itemID: harness.agentTab, query: EngineGrepQuery(query: "x"), timeout: .milliseconds(10)
            )
        }
    }
}
