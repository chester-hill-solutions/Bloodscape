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

    /// Point addressing is the only way to act on a surface that offers no handles — a canvas, a map, an
    /// editor. The property worth protecting is that it consults no handle at all and still delivers a
    /// real click through the same seam, so such a page is actionable rather than merely readable.
    @Test("a point click needs no handle and lands exactly where it was told")
    func pointClickNeedsNoHandle() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]

        let click = try await harness.controller.agentClickAt(
            itemID: harness.agentTab, point: EnginePoint(x: 240, y: 130), clickCount: 1)

        #expect(click.point == EnginePoint(x: 240, y: 130))
        #expect(clickCalls(tab).map(\.point) == [EnginePoint(x: 240, y: 130)])
        #expect(tab.requestedElementBoxHandles.isEmpty, "no handle was consulted, so none was re-derived")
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

    // Printable text uses native insertion. Named controls keep native key semantics.
    @Test("text insertion and named controls preserve their separate delivery semantics")
    func textAndControlDelivery() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10))]
        _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_2", text: "h1 \r\u{F702}")
        #expect(typedCharacters(tab) == ["h", "1", " ", "\r", "\u{F702}"])
        #expect(Array(keyDownNativeCodes(tab).suffix(2)) == [kVK_Return, kVK_LeftArrow])
    }

    /// A site shortcut is a character key plus modifiers. The engine event must carry both, or the page
    /// sees an unmodified `e` — the failure `FIELD-NOTES-9.md` §9 records as "no modifiers".
    @Test("a site-shortcut press carries the character, its native code and the requested modifiers")
    func pressKeyWithModifiers() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        _ = try await harness.controller.agentPressKey(
            itemID: harness.agentTab, handle: "eh_2", key: "e", modifiers: "option,cmd"
        )

        let events = keyEvents(tab)
        #expect(events.map(\.kind) == [.keyDown, .keyUp])
        #expect(events.map(\.character) == ["e", "e"])
        #expect(events.allSatisfy { $0.nativeKeyCode == kVK_ANSI_E })
        #expect(events.allSatisfy { $0.modifiers.contains(.option) && $0.modifiers.contains(.command) })
    }

    /// `FIELD-NOTES-16.md` §7: the space bar is a printable character and must reach the page as a
    /// space key, which is what keyboard activation of a checkbox uses. The catalogue accepts `Space`
    /// and normalises it to this single character before the seam sees it.
    @Test("the space bar is delivered as a space key")
    func spaceKeyIsDelivered() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "checkbox", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        _ = try await harness.controller.agentPressKey(
            itemID: harness.agentTab, handle: "eh_1", key: " "
        )

        let events = keyEvents(tab)
        #expect(events.map(\.character) == [" ", " "])
        #expect(events.allSatisfy { $0.nativeKeyCode == kVK_Space })
    }

    /// `FIELD-NOTES-16.md` §4: a checkbox's state is a boolean, and the write says so. The engine
    /// guard that refuses a non-checkbox is the reason this is not `set_field(value: "true")`.
    @Test("check writes the boolean and reports the page's state")
    func checkWritesABoolean() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.checkReport = EngineFieldWriteReport(
            status: .written, selector: "#consent", tag: "input", type: "checkbox",
            events: ["input", "change"], verified: true
        )

        let write = try await harness.controller.agentCheck(
            itemID: harness.agentTab, frameID: nil, selector: "#consent",
            checked: true, timeout: .seconds(1)
        )

        #expect(tab.checkRequests.count == 1)
        #expect(tab.checkRequests.first?.checked == true)
        #expect(tab.checkRequests.first?.selector == "#consent")
        #expect(write.tag == "input")
        #expect(write.type == "checkbox")
        #expect(write.verified)
        #expect(write.events == ["input", "change"])
    }

    @Test("a refused checkbox write carries the engine's reason")
    func checkRefusalIsTyped() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].checkReport = EngineFieldWriteReport(
            status: .refused, selector: "#name", tag: "input", type: "text",
            reason: "not a checkbox or radio; use set_field for a text field"
        )

        await #expect(throws: AgentPageActionError.fieldRefused(
            "not a checkbox or radio; use set_field for a text field"
        )) {
            _ = try await harness.controller.agentCheck(
                itemID: harness.agentTab, frameID: nil, selector: "#name",
                checked: true, timeout: .seconds(1)
            )
        }
    }

    /// `FIELD-NOTES-16.md` §5: `commit` must reach the engine as a blur request, not be dropped at
    /// the controller. A backend that cannot blur refuses instead of reporting a clean write.
    @Test("set_field with commit asks the engine to blur")
    func setFieldCommitReachesTheEngine() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.fieldWriteReport = EngineFieldWriteReport(
            status: .written, selector: "#zip", tag: "input", type: "text",
            events: ["input", "change", "blur"], verified: true
        )

        _ = try await harness.controller.agentSetField(
            itemID: harness.agentTab, frameID: nil, selector: "#zip",
            value: "H0H 0H0", commit: true, timeout: .seconds(1)
        )

        #expect(tab.requestedFieldCommits.count == 1)
        #expect(tab.requestedFieldCommits.first?.commit == true)
        #expect(tab.requestedFieldCommits.first?.selector == "#zip")
    }

    @Test("a named key with a modifier is delivered, and an unknown modifier is refused")
    func namedKeyModifiersAndRefusal() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        _ = try await harness.controller.agentPressKey(
            itemID: harness.agentTab, handle: "eh_2", key: "Tab", modifiers: "shift"
        )
        #expect(keyEvents(tab).allSatisfy { $0.modifiers.contains(.shift) && $0.nativeKeyCode == kVK_Tab })

        await #expect(throws: AgentPageActionError.unsupported) {
            _ = try await harness.controller.agentPressKey(
                itemID: harness.agentTab, handle: "eh_2", key: "e", modifiers: "hyper"
            )
        }
    }

    @Test("a character with no ANSI/US key sends no platform code rather than a guessed one")
    func unplaceableCharactersSendNoPlatformCode() async throws {        let harness = makeController()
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

    /// `FIELD-NOTES-9.md` §4 reports a previously-issued `si_…` becoming unresolvable after
    /// `set_pane_width`. The model's durable ids are supposed to survive a rearrangement; this pins
    /// that, so a future regression is a test failure rather than a field report.
    @Test("a pane width change does not re-mint the tab's durable id")
    func paneWidthKeepsIdentity() throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let before = harness.controller.workspace.allItems.map(\.id)
        try harness.controller.agentSetPaneWidth(itemID: harness.agentTab, width: .wide1280, customWidth: nil)
        #expect(harness.controller.workspace.item(harness.agentTab) != nil)
        #expect(harness.controller.workspace.allItems.map(\.id) == before)
    }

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

    // MARK: Driving an offscreen tab

    /// The agent's tabs live in the offscreen host, so "displayed in a pane" is not a precondition for
    /// driving them. This is the regression that matters: the old gate refused exactly the tabs an
    /// agent owns. Both verbs must act with the agent's space *not* active.
    @Test("both acting verbs act on a tab whose space the window is not showing")
    func otherSpaceStillActs() async throws {
        let harness = makeController(placement: .otherSpaceShowing)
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

    /// The second shape: the agent's space is active but a *different* tab is in the pane. The tab under
    /// test is still the session's own, so it acts.
    @Test("both acting verbs act on a background tab inside a displayed pane")
    func backgroundTabStillActs() async throws {
        let harness = makeController(placement: .backgroundTabInActiveSpace)
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]

        _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_1", text: "ok")

        #expect(clickCalls(tab).count == 2)
        #expect(typedCharacters(tab) == ["o", "k"])
    }

    /// The other side, kept: the displayed placement still acts, so the change is a widening and not a
    /// replacement.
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
