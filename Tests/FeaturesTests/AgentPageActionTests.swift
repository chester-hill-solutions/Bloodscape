import AppKit
import BaseKit
import Carbon.HIToolbox
import EngineBridge
import Features
import Foundation
import Testing

/// Acting on a page through the controller: what the engine is asked to do, and the ways it can be refused.
///
/// The engine here is the fake, so this covers the **seam**: which tab may be acted on, that the box is
/// re-derived rather than taken from an earlier read, that a stale handle is refused rather than turned into
/// a guessed position, and that typing sends a key-down carrying each character. The CEF half — turning these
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

    /// Where the agent's tab sits relative to what the window is displaying. The acting verbs require the
    /// tab to be the selected tab of a pane in the active space, so this is how each of the three states is
    /// built — and the two refusals are exactly the states the bug was measured in.
    private enum Placement: Equatable {
        /// The agent's space is the active one, and the tab is a pane's selected tab — displayed.
        case displayed
        /// The person's own space is the active one, so the agent's tab is in a space nothing is showing.
        case otherSpaceShowing
        /// The agent's space is active, but its pane shows a *different* tab — a background tab.
        case backgroundTabInActiveSpace
    }

    /// A controller with an agent profile and space, and one tab of the agent's own — the same harness the
    /// page-read tests use, extended with a `placement` so a test can put the tab where the acting
    /// precondition does or does not hold. The default is the displayed state, because that is the state an
    /// action is *for*; the refusals are the states to prove.
    private func makeController(
        extraItems: [SidebarItem] = [],
        placement: Placement = .displayed
    ) -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )

        let agentTab = SidebarItem(content: .tab(TabContent(url: nil)))
        // A second tab, so the background case can have a pane that is showing *something* in the agent's
        // space without showing the tab under test.
        let otherTab = SidebarItem(content: .tab(TabContent(url: nil)))
        let content: [ContentPane]
        switch placement {
        case .displayed:
            content = [ContentPane(itemID: agentTab.id)]
        case .otherSpaceShowing:
            content = []
        case .backgroundTabInActiveSpace:
            content = [ContentPane(itemID: otherTab.id)]
        }
        let space = Space(
            title: "Agent",
            profileID: agentProfile,
            unpinned: [agentTab, otherTab] + extraItems,
            content: content
        )
        workspace.windows[0].spaces.append(space)
        // Only the two displayed-ish placements make the agent's space the window's active one; the third
        // is the person's space, which is what a background agent really faces.
        if placement != .otherSpaceShowing {
            workspace.windows[0].activeSpaceID = space.id
        }

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        // The suite is about the model-side gate and the engine calls; the screen-side gate is
        // exercised by its own test. Without this, the test process (no active NSApplication) would
        // decide the app is not frontmost and refuse every successful-action case.
        controller.isInputPresented = { true }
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

    /// The characters a typing action sent, taken from the **key-down** events — the phase a real keystroke
    /// carries its text on. The key-ups that follow carry none.
    private func typedCharacters(_ tab: FakeEngineTab) -> [String] {
        tab.calls.compactMap { call in
            if case .sendKey(let event) = call, event.kind == .keyDown { return event.character }
            return nil
        }
    }

    /// Every key event typing sent, in order, so a test can assert the *sequence* and not merely that a
    /// character appeared somewhere in it.
    private func keyEvents(_ tab: FakeEngineTab) -> [EngineKeyEvent] {
        tab.calls.compactMap { call in
            if case .sendKey(let event) = call { return event }
            return nil
        }
    }

    /// The platform key code each key-down carried, in the order the keys were sent. Read from the key-down
    /// because that is the phase that carries a key's identity, and it is the only key code the seam carries:
    /// the delivered `NSEvent` has no DOM-code field and Chromium derives the DOM key from this one.
    private func keyDownNativeCodes(_ tab: FakeEngineTab) -> [Int] {
        keyEvents(tab).filter { $0.kind == .keyDown }.map(\.nativeKeyCode)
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

    @Test("typing clicks the element to focus it, then sends one key-down per character")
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

    /// What `type_text` **sends**, at the seam. The delivered half is now measured: on a scratch instance the
    /// fixture reported `value=hello` and the full trusted sequence a real keystroke produces
    /// (`keydown → keypress → beforeinput → input → keyup`) landing on its `text-field`, through the window's
    /// own delivery of an `NSEvent`. So the verb is **served** — this test's job is only to pin the shape the
    /// controller asks the backend for, so a later change to it is visible rather than silent.
    ///
    /// The shape is a key-down carrying the character, then a key-up. There is no separate character event:
    /// on AppKit the key-down inserts the text, so a character phase would be a call that does nothing (see
    /// ``EngineKeyEvent``).
    @Test("typing sends a key-down carrying the character, then a key-up, per character")
    func typingSendsTheKeySequence() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_2", text: "hi")

        #expect(
            keyEvents(tab).map(\.kind) == [.keyDown, .keyUp, .keyDown, .keyUp],
            "each character is a key-down and a key-up — no separate character phase"
        )
        #expect(
            keyEvents(tab).filter { $0.kind == .keyDown }.map(\.character) == ["h", "i"],
            "the key-down carries the text, which is how a real keystroke inserts it"
        )
        #expect(
            keyEvents(tab).filter { $0.kind == .keyUp }.map(\.character) == ["h", "i"], """
            the key-up carries the character it released: a real AppKit key-up does, and it is what a page's \
            `keyup` listener derives `event.key` from — measured, with it left empty the page reported \
            `key=Unidentified`
            """
        )
    }

    // MARK: The platform key code — the one key code the seam carries

    /// Each key-down carries a platform key code, taken from Apple's own ANSI/US virtual key constants — the
    /// code a real keystroke's `NSEvent` holds, and the one Chromium derives the DOM key from. There is no DOM
    /// code on the seam to assert beside it; that field was deleted because the delivered event has no slot for
    /// it and nothing read it (see ``EngineKeyEvent``).
    ///
    /// The constants used here are the same ones the controller uses (`Carbon.HIToolbox`'s `Events.h`), so the
    /// expected values are documented facts rather than the numbers the implementation happens to produce.
    @Test("each key-down carries the ANSI/US platform key code for its character")
    func platformKeyCodesAreDerivedFromTheCharacter() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        // h, 1, space, Return, and the left arrow — a letter, a digit, space, a named control key and an arrow.
        _ = try await harness.controller.agentTypeText(
            itemID: harness.agentTab, handle: "eh_2", text: "h1 \r\u{F702}"
        )

        #expect(
            keyDownNativeCodes(tab) == [kVK_ANSI_H, kVK_ANSI_1, kVK_Space, kVK_Return, kVK_LeftArrow],
            "platform codes: the ANSI/US positions for h, 1, space, Return and the left arrow"
        )
    }

    /// A character the mapping cannot place sends **no** platform code rather than a guessed one. `é` is not an
    /// ANSI/US key at all; `!` is the shifted form of the 1 key, and naming Shift+1 without sending Shift would
    /// describe an event that never happened.
    @Test("a character with no ANSI/US key sends no platform code rather than a guessed one")
    func unplaceableCharactersSendNoPlatformCode() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_2", text: "é!")

        #expect(keyDownNativeCodes(tab) == [0, 0], "neither places an unshifted ANSI/US key, so neither invents one")
    }

    /// The derivation is a pure function of the character: the same character yields the same code whether it
    /// appears twice in one call or again in a later call. The code is keyed on the character alone, so nothing
    /// here can drift with position or with the keys sent before it.
    @Test("the same character produces the same platform code, in order and across calls")
    func nativeKeyCodesAreNotOrderDependent() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10)),
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10)),
        ]

        _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_2", text: "hehe")
        _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_2", text: "he")

        let codes = keyDownNativeCodes(tab)
        #expect(codes.count == 6, "four characters from the first call and two from the second")
        #expect(codes[0] == codes[2] && codes[0] == codes[4], "h is the same code both times in the first call, and again in the second")
        #expect(codes[1] == codes[3] && codes[1] == codes[5], "e is the same code both times in the first call, and again in the second")
    }

    // MARK: Scope and shape — the same rules the reads and the tab verbs enforce

    @Test("a click on a foreign tab is refused, exactly as the reads are (SR-2)")
    func foreignTabIsRefused() async throws {
        let harness = makeController()
        // The user's own space, named explicitly: with the agent's tab displayed the *active* space is the
        // agent's, so this must not be read through `activeSpace`.
        let userSpace = try #require(harness.controller.workspace.windows.first?.spaces.first)
        let userTab = try #require(userSpace.unpinned.first?.id)

        await #expect(throws: AgentPageActionError.foreignItem(userTab)) {
            _ = try await harness.controller.agentClick(itemID: userTab, handle: "eh_1", clickCount: 1)
        }
        #expect(harness.engine.createdTabs.isEmpty, "a foreign refusal must not have touched the engine")
    }

    // MARK: The display precondition — the bug D2 fixes

    /// Acting in a space the window is not showing used to report success while the renderer received
    /// nothing. It is now refused with a typed error that names the space, and **nothing is sent**.
    @Test("both acting verbs refuse a tab whose space is not the active one, and send nothing")
    func otherSpaceIsRefused() async throws {
        let harness = makeController(placement: .otherSpaceShowing)
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "link", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        let expected = AgentPageActionError.notDisplayed(
            harness.agentTab, spaceID: harness.agentSpace, spaceTitle: "Agent"
        )
        await #expect(throws: expected) {
            _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        }
        await #expect(throws: expected) {
            _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_1", text: "x")
        }
        #expect(clickCalls(tab).isEmpty, "a tab in a background space must not receive a click")
        #expect(typedCharacters(tab).isEmpty, "and must not receive typing")
    }

    /// The second half of the precise condition: a **background tab inside a displayed pane** is not
    /// displayed either. The space is active, but no pane is showing this tab.
    @Test("a background tab inside a displayed pane is refused too")
    func backgroundTabIsRefused() async throws {
        let harness = makeController(placement: .backgroundTabInActiveSpace)
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "link", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        await #expect(throws: AgentPageActionError.notDisplayed(
            harness.agentTab, spaceID: harness.agentSpace, spaceTitle: "Agent"
        )) {
            _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        }
        #expect(clickCalls(tab).isEmpty)
    }

    /// The **screen** half of the precondition: the model can say "displayed" while the app is behind
    /// another application. The field measured the false success this refuses — `click` reported
    /// `"Clicked the element."` and the page received nothing.
    @Test("both acting verbs refuse a displayed tab when the app is not frontmost, and send nothing")
    func notFrontmostIsRefused() async throws {
        let harness = makeController(placement: .displayed)
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "link", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]
        harness.controller.isInputPresented = { false }

        let expected = AgentPageActionError.notFrontmost(harness.agentTab)
        await #expect(throws: expected) {
            _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        }
        await #expect(throws: expected) {
            _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_1", text: "x")
        }
        #expect(clickCalls(tab).isEmpty, "a click must not be sent when the app cannot present it")
        #expect(typedCharacters(tab).isEmpty, "and neither must typing")
    }

    /// The other side of the precondition, stated so a fix that simply refused everything would fail:
    /// when the tab *is* the selected tab of a pane in the active space, both verbs act.
    @Test("both acting verbs act when the tab is the selected tab of a pane in the active space")
    func displayedTabActs() async throws {
        let harness = makeController(placement: .displayed)
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        let click = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        let typing = try await harness.controller.agentTypeText(
            itemID: harness.agentTab, handle: "eh_1", text: "ok"
        )

        #expect(click.point == EnginePoint(x: 5, y: 5))
        #expect(typing.characterCount == 2)
        #expect(clickCalls(tab).count == 2, "the click itself, plus the click that focuses typing")
        #expect(typedCharacters(tab) == ["o", "k"])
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
