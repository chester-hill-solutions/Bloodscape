import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Reading a page through the controller: what comes back, and the ways it can fail.
///
/// The engine here is the fake, so this covers the **seam** — which tab may be read, that the byte
/// budget reaches the engine, that truncation is the engine's word and not the caller's guess, and
/// what each failure means. The CEF half (the JS bridge, the nonce, the byte cap applied to a body a
/// page actually sent) can only be exercised against a real browser, and is verified live instead.
///
/// **The tab under test is the agent's own.** These tests used to drive the bootstrapped user tab,
/// which a read now refuses (`AgentPageReadError.foreignItem` — `SECURITY-REVIEW.md` SR-2), so the
/// setup builds an agent profile and space and reads a tab in *that*. The read mechanics are
/// unchanged; what changed is which tab is a legitimate subject.
@MainActor
@Suite("Reading a page")
struct PageReadTests {

    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var agentSpace: SpaceID
        var agentTab: SidebarItemID
    }

    /// A controller with an agent profile and space, and one tab of the agent's own. `extraItems`
    /// land in the agent's space too, so an easel is the agent's easel and not a foreign one.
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
        return Harness(controller: controller, engine: engine, agentSpace: space.id, agentTab: agentTab.id)
    }

    /// Gives the agent's tab a browser, which is the precondition the read requires — a displayed tab
    /// has one, and a tab nothing has displayed does not.
    private func giveTheTabABrowser(_ harness: Harness) {
        _ = harness.controller.makeTab(for: harness.agentTab, in: NSView(), bounds: .zero)
    }

    @Test("the page's text comes back, and the byte budget reached the engine")
    func readsThePageText() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].pageText = "hello from the page"

        let page = try await harness.controller.agentPageText(
            itemID: harness.agentTab, maxBytes: 1024, timeout: .seconds(1)
        )

        #expect(page.text == "hello from the page")
        #expect(page.isTruncated == false, "nothing was cut")
        #expect(
            harness.engine.createdTabs[0].requestedPageTextBudgets == [1024],
            "the cap has to reach the engine; applying it further up would hide a mis-sized budget"
        )
    }

    // MARK: Bot challenges (#14)

    @Test("an interactive challenge is reported and the page receives no input")
    func interactiveChallengeIsNeverTouched() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.pageText = "Verify you are human"

        let page = try await harness.controller.agentPageText(
            itemID: harness.agentTab, maxBytes: 1024, timeout: .seconds(1)
        )

        #expect(page.challenge?.kind == .interactive)
        #expect(page.challenge?.signal == "verify you are human")
        #expect(page.challenge?.action.contains("person") == true)
        #expect(!tab.calls.contains { if case .sendClick = $0 { return true }; return false })
        #expect(!tab.calls.contains { if case .sendKey = $0 { return true }; return false })
    }

    @Test("a non-interactive challenge is waited for once, and a cleared page is returned")
    func nonInteractiveChallengeGetsABoundedWait() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        var reads = 0
        tab.pageTextRead = {
            reads += 1
            return reads == 1
                ? .init(text: "Just a moment...", isTruncated: false)
                : .init(text: "The real page", isTruncated: false)
        }

        let page = try await harness.controller.agentPageText(
            itemID: harness.agentTab, maxBytes: 1024, timeout: .seconds(1)
        )

        #expect(reads == 2, "a non-interactive challenge is re-read once, not returned immediately")
        #expect(page.text == "The real page")
        #expect(page.challenge == nil, "the cleared page is ordinary, so no challenge is reported")
    }

    @Test("a non-interactive challenge that does not clear reports the wait")
    func nonInteractiveChallengeThatPersists() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.pageTextRead = {
            .init(text: "Checking your browser before accessing", isTruncated: false)
        }

        let page = try await harness.controller.agentPageText(
            itemID: harness.agentTab, maxBytes: 1024, timeout: .seconds(1)
        )

        #expect(page.challenge?.kind == .nonInteractive)
        #expect(page.challenge?.waitedMs != nil, "the report says it waited and still saw the challenge")
    }

    @Test("a long article that mentions a challenge is read as content")
    func longArticleIsNotAChallenge() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.pageTextRead = {
            .init(text: "An article about captcha and access denied screens.",
                  isTruncated: true, totalBytes: 40_000)
        }

        let page = try await harness.controller.agentPageText(
            itemID: harness.agentTab, maxBytes: 1024, timeout: .seconds(1)
        )
        #expect(page.challenge == nil)
    }

    /// The **acting** verbs refuse a tab that is not displayed; a read must not, and this is the test that
    /// keeps the two apart. The agent's space here is not the window's active one and no pane shows the tab,
    /// so the read is working on exactly the state the acting verbs now refuse — and it still answers.
    @Test("a read works on a tab that is not displayed, unlike the acting verbs")
    func readsANonDisplayedTab() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].pageText = "still readable"

        // Precondition of the contrast: nothing is displaying this tab.
        #expect(
            harness.controller.activeSpace?.content.contains { $0.itemID == harness.agentTab } != true,
            "the harness must leave the agent's tab undisplayed for this contrast to mean anything"
        )

        let page = try await harness.controller.agentPageText(
            itemID: harness.agentTab, maxBytes: 1024, timeout: .seconds(1)
        )

        #expect(page.text == "still readable", "a read is not gated on the tab being displayed")
    }

    @Test("a page longer than the budget is a prefix, and says so")
    func reportsTruncation() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].pageText = String(repeating: "a", count: 100)

        let page = try await harness.controller.agentPageText(
            itemID: harness.agentTab, maxBytes: 10, timeout: .seconds(1)
        )

        #expect(page.text.count == 10)
        #expect(page.isTruncated, "10 bytes of a 100-byte page is a prefix, not a short page")
    }

    /// The case the whole capability argument turns on: a read is granted as `read:page`, so it must
    /// not be able to make the browser fetch anything. Creating a browser for an unloaded tab would
    /// issue a network request as a side effect of a read.
    @Test("a tab with no browser is refused, and the read does not give it one")
    func refusesATabWithNoBrowser() async throws {
        let harness = makeController()

        await #expect(throws: AgentPageReadError.noBrowser(harness.agentTab)) {
            try await harness.controller.agentPageText(
                itemID: harness.agentTab, maxBytes: 64, timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "a read must not bring a browser into existence")
    }

    @Test("a page that never answers is a timeout, not a hang and not an empty page")
    func reportsATimeout() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].stallsReads = true

        await #expect(throws: AgentPageReadError.timedOut(harness.agentTab)) {
            try await harness.controller.agentPageText(
                itemID: harness.agentTab, maxBytes: 64, timeout: .milliseconds(10)
            )
        }
    }

    @Test("an easel is not a page, and is told apart from a tab with no browser")
    func refusesAnItemThatIsNotAPage() async throws {
        // The easel is the agent's own — in the agent's space — so this reaches the *kind* check
        // rather than stopping at the scope check one line earlier. A foreign easel would prove the
        // wrong thing, which is why the item is placed rather than borrowed.
        let easel = SidebarItem(content: .easel(EaselContent(title: "Scratch")))
        let harness = makeController(extraItems: [easel])

        await #expect(throws: AgentPageReadError.notAPage(easel.id)) {
            try await harness.controller.agentPageText(
                itemID: easel.id, maxBytes: 64, timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "an easel has no page, and asking must not invent one")
    }

    @Test("an unknown tab id is refused before anything is asked of the engine")
    func refusesAnUnknownTab() async throws {
        let harness = makeController()
        let missing = SidebarItemID(rawValue: "si_nope")

        await #expect(throws: AgentPageReadError.noSuchItem(missing)) {
            try await harness.controller.agentPageText(itemID: missing, maxBytes: 64, timeout: .milliseconds(10))
        }
        #expect(harness.engine.createdTabs.isEmpty)
    }

    // MARK: The distilled read — the same seam, a different bound

    @Test("the page's structure comes back, and the node budget reached the engine")
    func readsTheDistilledDOM() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].distilledDOM = EngineDistilledDOM(
            title: "Crab",
            lang: "en-GB",
            url: "https://example.com/",
            headings: [.init(level: 1, text: "Welcome"), .init(level: 2, text: "Details")],
            links: [.init(text: "Docs", href: "https://example.com/docs")],
            nodeCount: 3,
            isTruncated: false
        )

        let page = try await harness.controller.agentDistilledPage(
            itemID: harness.agentTab, maxNodes: 400, timeout: .seconds(1)
        )

        #expect(page.title == "Crab")
        #expect(page.lang == "en-GB")
        #expect(page.url == "https://example.com/")
        #expect(page.headings == [.init(level: 1, text: "Welcome"), .init(level: 2, text: "Details")])
        #expect(page.links == [.init(text: "Docs", href: "https://example.com/docs")])
        #expect(page.nodeCount == 3)
        #expect(page.isTruncated == false)
        #expect(
            harness.engine.createdTabs[0].requestedNodeBudgets == [400],
            "the bound has to reach the engine; applying it further up would hide a mis-sized budget"
        )
    }

    @Test("a distilled read of a foreign tab is refused, exactly as a text read is (SR-2)")
    func refusesAForeignTabForADistilledRead() async throws {
        let harness = makeController()
        // The bootstrapped user space is the active one; its tab belongs to the user, not the agent.
        let userSpace = try #require(harness.controller.activeSpace?.id)
        let userTab = try #require(harness.controller.workspace.space(userSpace)?.unpinned.first?.id)

        await #expect(throws: AgentPageReadError.foreignItem(userTab)) {
            try await harness.controller.agentDistilledPage(
                itemID: userTab, maxNodes: 100, timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "a foreign refusal must not have touched the engine")
    }

    /// The same capability argument as the text read: a distilled read is granted as `read:page`, so it
    /// must not be able to make the browser fetch anything. A tab with no browser is refused, not given one.
    @Test("a distilled read of a tab with no browser is refused, and does not give it one")
    func refusesATabWithNoBrowserForADistilledRead() async throws {
        let harness = makeController()

        await #expect(throws: AgentPageReadError.noBrowser(harness.agentTab)) {
            try await harness.controller.agentDistilledPage(
                itemID: harness.agentTab, maxNodes: 100, timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "a read must not bring a browser into existence")
    }

    // MARK: The element read — the same seam, a bound on elements

    @Test("the page's addressable elements come back, and the handle budget reached the engine")
    func readsTheElementHandles() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].elementHandles = EngineElementHandles(
            elements: [
                .init(handle: "eh_1", role: "link", text: "Docs", box: .init(x: 1, y: 2, width: 3, height: 4)),
                .init(handle: "eh_2", role: "button", text: "Go", box: nil),
            ],
            isTruncated: false
        )

        let page = try await harness.controller.agentPageElements(
            itemID: harness.agentTab, maxHandles: 200, timeout: .seconds(1)
        )

        #expect(page.elements.count == 2)
        #expect(page.elements[0].handle == "eh_1")
        #expect(page.elements[0].role == "link")
        #expect(page.elements[0].text == "Docs")
        #expect(page.elements[0].box == EngineElementHandles.Box(x: 1, y: 2, width: 3, height: 4))
        #expect(page.elements[1].handle == "eh_2")
        #expect(page.elements[1].box == nil)
        #expect(page.isTruncated == false)
        #expect(
            harness.engine.createdTabs[0].requestedHandleBudgets == [200],
            "the bound has to reach the engine; applying it further up would hide a mis-sized budget"
        )
    }

    /// The page's truncation is its own word, carried through unchanged: the fake cannot run the script,
    /// so the controller must not invent a bound of its own and must not reinterpret what the page said.
    @Test("a page that hit the handle bound says so, and the controller passes that through")
    func reportsElementTruncationFromThePage() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].elementHandles = EngineElementHandles(
            elements: [.init(handle: "eh_1", role: "button", text: "Go", box: nil)],
            isTruncated: true
        )

        let page = try await harness.controller.agentPageElements(
            itemID: harness.agentTab, maxHandles: 1, timeout: .seconds(1)
        )

        #expect(page.elements.count == 1)
        #expect(page.isTruncated, "the page stopped early, and only the page can know that")
    }

    @Test("an element read of a foreign tab is refused, exactly as the other reads are (SR-2)")
    func refusesAForeignTabForAnElementRead() async throws {
        let harness = makeController()
        let userSpace = try #require(harness.controller.activeSpace?.id)
        let userTab = try #require(harness.controller.workspace.space(userSpace)?.unpinned.first?.id)

        await #expect(throws: AgentPageReadError.foreignItem(userTab)) {
            try await harness.controller.agentPageElements(
                itemID: userTab, maxHandles: 100, timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "a foreign refusal must not have touched the engine")
    }

    /// The same capability argument as the other two reads: an element read is granted as `read:page`, so
    /// it must not be able to make the browser fetch anything. A tab with no browser is refused, not given one.
    @Test("an element read of a tab with no browser is refused, and does not give it one")
    func refusesATabWithNoBrowserForAnElementRead() async throws {
        let harness = makeController()

        await #expect(throws: AgentPageReadError.noBrowser(harness.agentTab)) {
            try await harness.controller.agentPageElements(
                itemID: harness.agentTab, maxHandles: 100, timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "a read must not bring a browser into existence")
    }

    @Test("a page that never answers an element read is a timeout, not a hang and not an empty list")
    func reportsATimeoutForAnElementRead() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].stallsReads = true

        await #expect(throws: AgentPageReadError.timedOut(harness.agentTab)) {
            try await harness.controller.agentPageElements(
                itemID: harness.agentTab, maxHandles: 100, timeout: .milliseconds(10)
            )
        }
    }

    /// `FIELD-NOTES-9.md` §5: a wedged renderer can still report `is_loading: false` and `progress: 1`.
    /// The read's own timeout is the honest fact, so it is recorded on the tab and published by
    /// `get_tab`; a later successful read clears it.
    @Test("a timed-out read is recorded on the tab, and a successful read clears it")
    func aTimedOutReadIsPublishedAndCleared() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.stallsReads = true

        await #expect(throws: AgentPageReadError.timedOut(harness.agentTab)) {
            try await harness.controller.agentPageText(
                itemID: harness.agentTab, maxBytes: 1024, timeout: .milliseconds(10)
            )
        }
        #expect(harness.controller.agentTabObservation(harness.agentTab)?.lastPageReadTimedOutAt != nil)

        tab.stallsReads = false
        tab.pageText = "recovered"
        _ = try await harness.controller.agentPageText(
            itemID: harness.agentTab, maxBytes: 1024, timeout: .seconds(1)
        )
        #expect(harness.controller.agentTabObservation(harness.agentTab)?.lastPageReadTimedOutAt == nil)
    }

    // MARK: Scoped element reads — the handle for a row that has no interactive role

    /// A scoped read is the same seam with the caller's selector, so the selector has to reach the
    /// engine — applying it above the seam would hide a backend that cannot honour it.
    @Test("a scoped element read reaches the engine with its selector and carries DOM identity")
    func scopedElementReadReachesTheEngine() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.supportsScopedElementReads = true
        tab.elementHandles = EngineElementHandles(
            elements: [
                .init(
                    handle: "eh_row_1", role: "passage", text: "Q3 report.xlsx",
                    box: .init(x: 10, y: 20, width: 300, height: 24),
                    tag: "strong", id: "row-1", name: "q3-report"
                ),
            ],
            isTruncated: false
        )

        let page = try await harness.controller.agentPageElements(
            itemID: harness.agentTab,
            frameID: nil,
            scopeSelector: ".DNoYtb",
            maxHandles: 200,
            timeout: .seconds(1)
        )

        #expect(tab.requestedHandleScopes == [".DNoYtb"])
        #expect(page.elements.first?.handle == "eh_row_1")
        #expect(page.elements.first?.role == "passage")
        #expect(page.elements.first?.tag == "strong")
        #expect(page.elements.first?.id == "row-1")
        #expect(page.elements.first?.name == "q3-report")
    }

    /// A selector the page refused is a caller mistake with its own error. An empty list would read as
    /// "the page has no such row", which sends the caller looking in the wrong place.
    @Test("an invalid scoped selector is refused, never reported as an empty page")
    func invalidScopedSelectorIsRefused() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.supportsScopedElementReads = true
        tab.elementHandles = EngineElementHandles(
            elements: [], isTruncated: false, invalidSelector: true
        )

        await #expect(throws: AgentPageReadError.invalidSelector(".not(")) {
            try await harness.controller.agentPageElements(
                itemID: harness.agentTab,
                frameID: nil,
                scopeSelector: ".not(",
                maxHandles: 200,
                timeout: .seconds(1)
            )
        }
    }

    /// A backend that cannot enumerate a selector says `unsupported` up front instead of letting the
    /// call wait out a timeout or handing back a plausible empty list.
    @Test("a backend without selector support refuses a scoped read as unsupported")
    func unsupportedScopedReadIsRefused() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)

        await #expect(throws: AgentPageReadError.scopedReadUnsupported) {
            try await harness.controller.agentPageElements(
                itemID: harness.agentTab,
                frameID: nil,
                scopeSelector: ".row",
                maxHandles: 200,
                timeout: .seconds(1)
            )
        }
    }

    // MARK: The cursor

    /// The cursor reaches the engine — not just the surface — and the engine's answer carries the
    /// three new facts back. `requestedPageTextOffsets` is the proof the offset was passed rather than
    /// dropped at the seam, the same way `requestedPageTextBudgets` proves the cap.
    @Test("the cursor reaches the engine, and the answer carries the next offset and generation")
    func pagesThroughTheController() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.pageText = "Café — déjà"
        tab.pageTextGeneration = 5

        let page = try await harness.controller.agentPageText(
            itemID: harness.agentTab,
            frameID: nil,
            offset: 0,
            expectedMutationGen: nil,
            maxBytes: 4,
            timeout: .seconds(1)
        )

        #expect(tab.requestedPageTextOffsets == [0], "the offset has to reach the engine")
        #expect(page.offset == 0)
        #expect(page.text == "Caf", "a four-byte budget lands inside the é, which must not be split")
        #expect(page.nextOffset == 3, "the cursor moves by the bytes returned, not the budget")
        #expect(page.mutationGen == 5)
        #expect(page.isTruncated)
        #expect(page.status == .more)
    }

    @Test("a stale token is refused with the current generation, not read at the old offset")
    func staleTokenThroughTheController() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.pageText = "0123456789"
        tab.pageTextGeneration = 9

        let page = try await harness.controller.agentPageText(
            itemID: harness.agentTab,
            frameID: nil,
            offset: 4,
            expectedMutationGen: 8,
            maxBytes: 4,
            timeout: .seconds(1)
        )

        #expect(tab.requestedPageTextOffsets == [4])
        #expect(page.text == "", "a stale read must not hand back a slice of the changed page")
        #expect(page.staleMutationGen == 9)
        #expect(page.mutationGen == 9)
        #expect(page.nextOffset == 0)
        #expect(page.status == .stale)
    }
}
