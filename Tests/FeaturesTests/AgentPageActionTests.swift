import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Acting on a page through the controller: what the engine is asked to do, and the ways it can be refused.
///
/// The engine here is the fake, so this covers the **seam**: which tab may be acted on, that the box is
/// re-derived rather than taken from an earlier read, that a stale handle is refused rather than turned into
/// a guessed position, and that typing sends one character event per character. The CEF half — turning these
/// two seam calls into real mouse and key events through Chromium's input pipeline — can only be exercised
/// against a real browser, and is verified live instead.
///
/// **The tab under test is the agent's own.** Acting is scoped exactly as reading is (`SECURITY-REVIEW.md`
/// SR-2), so the setup builds an agent profile and space and acts on a tab in *that*.
@MainActor
@Suite("Acting on a page")
struct AgentPageActionTests {

    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var agentSpace: SpaceID
        var agentTab: SidebarItemID
    }

    /// A controller with an agent profile and space, and one tab of the agent's own — the same harness the
    /// page-read tests use, so the two seams are exercised on identically-shaped state.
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

    /// Gives the agent's tab a browser, which is the precondition an action requires — a displayed tab has
    /// one, and a tab nothing has displayed does not.
    private func giveTheTabABrowser(_ harness: Harness) {
        _ = harness.controller.makeTab(for: harness.agentTab, in: NSView(), bounds: .zero)
    }

    /// A page that reports one addressable link, with the box the *read* would have returned.
    private func pageWithOneLink(_ tab: FakeEngineTab, box: EngineElementHandles.Box) {
        tab.elementHandles = EngineElementHandles(
            elements: [.init(handle: "eh_1", role: "link", text: "Docs", box: box)],
            isTruncated: false
        )
    }

    private func clickCalls(_ tab: FakeEngineTab) -> [(point: EnginePoint, clickCount: Int)] {
        tab.calls.compactMap { call in
            if case .sendClick(let point, let count) = call { return (point, count) }
            return nil
        }
    }

    private func typedCharacters(_ tab: FakeEngineTab) -> [String] {
        tab.calls.compactMap { call in
            if case .sendKey(let event) = call { return event.character }
            return nil
        }
    }

    // MARK: Clicking — the re-derivation is the point

    /// The assertion that proves the re-derivation: the box the read returned is **not** the box the click
    /// uses, and when the page moves the element between two actions, each action uses the box that was
    /// current at *its* moment. A controller that trusted the read (or cached the first re-derivation) would
    /// send the second click to the first box's centre.
    @Test("a click uses the box re-derived at click time, not the box from an earlier read")
    func clickUsesTheReDerivedBox() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        // The read's box: a one-pixel square at the origin, whose centre (1.5, 1.5) is nowhere a click
        // should land, so a controller that used it would be caught here.
        pageWithOneLink(tab, box: .init(x: 1, y: 1, width: 1, height: 1))
        // The re-derived boxes, in order: the element has moved, then moved again.
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "link", box: .init(x: 0, y: 0, width: 10, height: 10)),
            EngineElementBoxSlot(found: true, role: "link", box: .init(x: 100, y: 100, width: 20, height: 20)),
        ]

        let first = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        let second = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)

        #expect(first.point == EnginePoint(x: 5, y: 5), "the centre of the first re-derived box")
        #expect(
            second.point == EnginePoint(x: 110, y: 110),
            "the centre of the SECOND re-derived box — a cached or read box would land at (5, 5) or (1.5, 1.5)"
        )
        #expect(first.role == "link", "the element's role is re-derived with the box and returned as evidence")
        #expect(
            clickCalls(tab).map(\.point) == [EnginePoint(x: 5, y: 5), EnginePoint(x: 110, y: 110)],
            "each click sends a mouse event at its own re-derived centre, in order"
        )
        #expect(
            !tab.calls.contains(.sendClick(EnginePoint(x: 1.5, y: 1.5), clickCount: 1)),
            "the click must never land at the earlier read's box centre"
        )
        #expect(tab.requestedElementBoxHandles == ["eh_1", "eh_1"], "the box was re-derived for each click")
    }

    /// The seam verb the controller calls is one click; the CEF backend expands it into a mouse-down and a
    /// mouse-up. Over the fake we assert the single call and its count, because the down/up sequence is the
    /// backend's mapping of this one seam call and is unverifiable without a real browser.
    @Test("a double click carries a click count of two")
    func doubleClickCarriesTheCount() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "button", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        let click = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 2)

        #expect(click.clickCount == 2)
        #expect(click.role == "button")
        #expect(clickCalls(tab).map(\.point) == [EnginePoint(x: 5, y: 5)])
        #expect(clickCalls(tab).map(\.clickCount) == [2])
    }

    /// The design working: a handle the DOM no longer has is detected by **absence**, so the action is
    /// refused with the typed error rather than resolved to a guessed position.
    @Test("a handle the DOM no longer has is refused, and nothing is clicked")
    func unknownHandleIsRefused() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [EngineElementBoxSlot(found: false)]

        await #expect(throws: AgentPageActionError.noSuchHandle("eh_9")) {
            _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_9", clickCount: 1)
        }
        #expect(clickCalls(tab).isEmpty, "a stale handle must not become a click at a guessed position")
    }

    @Test("a page that never reports the element's position is a timeout, not a hang")
    func reportsATimeout() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        // No slots set: the page never answers, which is what the empty default models.

        await #expect(throws: AgentPageActionError.timedOut(harness.agentTab)) {
            _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        }
    }

    // MARK: Typing — focus, then one character per character

    @Test("typing clicks the element to focus it, then sends one character event per character")
    func typingSendsOneCharacterPerCharacter() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 100, height: 20))
        ]

        let typing = try await harness.controller.agentTypeText(
            itemID: harness.agentTab, handle: "eh_2", text: "abc"
        )

        #expect(typing.handle == "eh_2")
        #expect(typing.role == "textbox")
        #expect(typing.characterCount == 3, "the count is what was actually sent")
        #expect(
            clickCalls(tab).map(\.point) == [EnginePoint(x: 50, y: 10)],
            "focus is taken by clicking the element's re-derived centre before anything is typed"
        )
        #expect(clickCalls(tab).map(\.clickCount) == [1])
        #expect(typedCharacters(tab) == ["a", "b", "c"])
    }

    /// Non-ASCII is sent as characters rather than folded or dropped: the *limit* is documented on the seam
    /// and the tool, but the controller must not silently mangle input to stay within it.
    @Test("a non-ASCII string is sent as characters, one event each, and not folded")
    func nonASCIIIsSentAsCharacters() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 100, height: 20))
        ]

        let typing = try await harness.controller.agentTypeText(
            itemID: harness.agentTab, handle: "eh_2", text: "café"
        )

        #expect(typing.characterCount == 4)
        #expect(typedCharacters(tab) == ["c", "a", "f", "é"], "each character survives verbatim into its own event")
    }

    @Test("every key event typing sends is a character event, the path that inserts text")
    func typingSendsOnlyCharacterEvents() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_2", text: "hi")

        let kinds = tab.calls.compactMap { call -> EngineKeyEvent.Kind? in
            if case .sendKey(let event) = call { return event.kind }
            return nil
        }
        #expect(kinds == [.char, .char], "text input is the character event, not a key-down/up pair")
    }

    // MARK: Scope and shape — the same rules the reads and the tab verbs enforce

    @Test("a click on a foreign tab is refused, exactly as the reads are (SR-2)")
    func foreignTabIsRefused() async throws {
        let harness = makeController()
        let userSpace = try #require(harness.controller.activeSpace?.id)
        let userTab = try #require(harness.controller.workspace.space(userSpace)?.unpinned.first?.id)

        await #expect(throws: AgentPageActionError.foreignItem(userTab)) {
            _ = try await harness.controller.agentClick(itemID: userTab, handle: "eh_1", clickCount: 1)
        }
        #expect(harness.engine.createdTabs.isEmpty, "a foreign refusal must not have touched the engine")
    }

    @Test("acting on a tab with no browser is refused, and does not give it one")
    func noBrowserIsRefused() async throws {
        let harness = makeController()

        await #expect(throws: AgentPageActionError.noBrowser(harness.agentTab)) {
            _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        }
        await #expect(throws: AgentPageActionError.noBrowser(harness.agentTab)) {
            _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_1", text: "x")
        }
        #expect(harness.engine.createdTabs.isEmpty, "acting must not bring a browser into existence")
    }

    @Test("an easel is not a page, and is told apart from a tab with no browser")
    func anEaselIsRefused() async throws {
        let easel = SidebarItem(content: .easel(EaselContent(title: "Scratch")))
        let harness = makeController(extraItems: [easel])

        await #expect(throws: AgentPageActionError.notAPage(easel.id)) {
            _ = try await harness.controller.agentClick(itemID: easel.id, handle: "eh_1", clickCount: 1)
        }
        #expect(harness.engine.createdTabs.isEmpty, "an easel has no page, and asking must not invent one")
    }

    @Test("an unknown tab id is refused before anything is asked of the engine")
    func unknownTabIsRefused() async throws {
        let harness = makeController()
        let missing = SidebarItemID(rawValue: "si_nope")

        await #expect(throws: AgentPageActionError.noSuchItem(missing)) {
            _ = try await harness.controller.agentClick(itemID: missing, handle: "eh_1", clickCount: 1)
        }
        #expect(harness.engine.createdTabs.isEmpty)
    }
}
