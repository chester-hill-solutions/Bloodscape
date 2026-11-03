import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The agent's selector wait: it returns **evidence** when the element appears, evidence-with-`timedOut`
/// when it does not, and the same scope rules the acting verbs enforce (`SECURITY-REVIEW.md` SR-2).
///
/// The engine here is the fake, so this covers the **seam**: that the caller's selector reaches the engine,
/// that an element appearing between probes is found, that a budget running out is an observation rather
/// than a throw (matching `wait_for_navigation`'s choice), and that a foreign tab is refused. Real selector
/// matching against a live DOM is verified separately, because the fake cannot evaluate CSS.
@MainActor
@Suite("Agent selector wait")
struct AgentSelectorWaitTests {

    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var agentTab: SidebarItemID
    }

    private func makeController(extraItems: [SidebarItem] = []) -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )

        let agentTab = SidebarItem(content: .tab(TabContent(url: nil)))
        let space = Space(title: "Agent", profileID: agentProfile, unpinned: [agentTab] + extraItems)
        workspace.windows[0].spaces.append(space)

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        return Harness(controller: controller, engine: engine, agentTab: agentTab.id)
    }

    private func giveTheTabABrowser(_ harness: Harness) {
        _ = harness.controller.makeTab(for: harness.agentTab, in: NSView(), bounds: .zero)
    }

    @Test("the wait returns found-with-evidence, and the caller's selector reached the engine")
    func findsAnElementThatAppears() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        // Not found, not found, then found — the element appears between probes, in probe order.
        tab.selectorMatches = [
            EngineSelectorMatch(matched: false),
            EngineSelectorMatch(matched: false),
            EngineSelectorMatch(
                matched: true,
                found: true,
                handle: "eh_7",
                role: "button",
                box: .init(x: 10, y: 20, width: 30, height: 40)
            ),
        ]

        // This case checks probe order and returned evidence, not elapsed time. The full suite
        // shares the main actor with native-view tests, which can postpone the next probe beyond
        // two seconds. Keep a generous ceiling here; deadline behavior is covered separately below.
        // It is a hang detector, not a latency assertion: the suite's startup work alone measures
        // ~4 s on an idle runner, and a busy runner has pushed both this wait and its neighbours
        // past ten seconds together.
        let observation = try await harness.controller.agentWaitForSelector(
            itemID: harness.agentTab, selector: "#go", timeout: .seconds(60)
        )

        #expect(observation.found, "the element appeared within the budget")
        #expect(observation.timedOut == false, "found before the budget, so nothing timed out")
        #expect(observation.pageAnswered)
        #expect(observation.handle == "eh_7")
        #expect(observation.role == "button")
        #expect(observation.box == EngineElementHandles.Box(x: 10, y: 20, width: 30, height: 40))
        #expect(observation.selector == "#go", "the evidence names the selector it is about")
        #expect(
            tab.requestedSelectors.allSatisfy { $0 == "#go" },
            "the caller's selector must reach the engine verbatim; normalising it would match something else"
        )
        #expect(tab.requestedSelectors.count == 3, "found on the third probe")
    }

    /// §5's rule, stated as a test: a budget that runs out is **evidence**, not a thrown error — exactly
    /// what `wait_for_navigation` does. A caller that had to catch an exception to learn "not yet" would
    /// treat a slow page as a broken tool.
    @Test("a budget that runs out returns timed-out evidence and does not throw")
    func budgetRunsOut() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.selectorMatches = [EngineSelectorMatch(matched: false)]

        let observation = try await harness.controller.agentWaitForSelector(
            itemID: harness.agentTab, selector: ".spinner", timeout: .milliseconds(60)
        )

        #expect(observation.timedOut, "the wait gave up rather than finding the element")
        #expect(observation.pageAnswered, "the page answered every probe — it just never matched")
        #expect(observation.found == false)
        #expect(observation.matched == false, "and matched nothing, which is not the same as not having asked")
    }

    /// The distinction the tool is built on, proven at the seam: matched-but-hidden is found == false but
    /// matched == true. A caller waiting for a spinner to *vanish* gets a different answer from one whose
    /// selector matches nothing at all.
    @Test("a selector matching a hidden element reports matched but not found")
    func hiddenElementIsMatchedButNotFound() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].selectorMatches = [
            EngineSelectorMatch(matched: true, found: false)
        ]

        let observation = try await harness.controller.agentWaitForSelector(
            itemID: harness.agentTab, selector: ".spinner", timeout: .milliseconds(60)
        )

        #expect(observation.matched, "the element is in the DOM")
        #expect(observation.found == false, "but it has no positive-area box, so it is not addressable")
        #expect(observation.timedOut)
    }

    @Test("a page that never answers reports pageAnswered == false rather than no match")
    func pageNeverAnswers() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        // No selectorMatches set: every probe gets no answer, which is what the empty default models.

        let observation = try await harness.controller.agentWaitForSelector(
            itemID: harness.agentTab, selector: "#go", timeout: .milliseconds(60)
        )

        #expect(observation.pageAnswered == false)
        #expect(observation.found == false)
        #expect(observation.timedOut)
    }

    @Test("an invalid selector is refused at once rather than spending the budget on it")
    func invalidSelectorIsRefused() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].selectorMatches = [EngineSelectorMatch(invalid: true)]

        await #expect(throws: AgentWaitError.invalidSelector("<<")) {
            _ = try await harness.controller.agentWaitForSelector(
                itemID: harness.agentTab, selector: "<<", timeout: .seconds(2)
            )
        }
    }

    // MARK: Scope and shape — the same rules the acting verbs enforce

    @Test("a foreign tab is refused, exactly as the reads and acting verbs are (SR-2)")
    func foreignTabIsRefused() async throws {
        let harness = makeController()
        let userSpace = try #require(harness.controller.activeSpace?.id)
        let userTab = try #require(harness.controller.workspace.space(userSpace)?.unpinned.first?.id)

        await #expect(throws: AgentWaitError.foreignItem(userTab)) {
            _ = try await harness.controller.agentWaitForSelector(
                itemID: userTab, selector: "#go", timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "a foreign refusal must not have touched the engine")
    }

    /// A selector wait has to *ask the page*, so a tab with no browser is refused rather than given one —
    /// the same capability argument the page reads make.
    @Test("a tab with no browser is refused, and the wait does not give it one")
    func noBrowserIsRefused() async throws {
        let harness = makeController()

        await #expect(throws: AgentWaitError.noBrowser(harness.agentTab)) {
            _ = try await harness.controller.agentWaitForSelector(
                itemID: harness.agentTab, selector: "#go", timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "waiting must not bring a browser into existence")
    }

    @Test("an easel is not a page and is told apart from a tab with no browser")
    func anEaselIsRefused() async throws {
        let easel = SidebarItem(content: .easel(EaselContent(title: "Scratch")))
        let harness = makeController(extraItems: [easel])

        await #expect(throws: AgentWaitError.notATab(easel.id)) {
            _ = try await harness.controller.agentWaitForSelector(
                itemID: easel.id, selector: "#go", timeout: .milliseconds(10)
            )
        }
    }

    @Test("an unknown tab id is refused before anything is asked of the engine")
    func unknownTabIsRefused() async throws {
        let harness = makeController()
        let missing = SidebarItemID(rawValue: "si_nope")

        await #expect(throws: AgentWaitError.noSuchItem(missing)) {
            _ = try await harness.controller.agentWaitForSelector(
                itemID: missing, selector: "#go", timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty)
    }
}
