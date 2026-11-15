import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@MainActor
@Suite("Cooperation authority at the controller boundary")
struct CooperationAuthorityTests {
    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var userTab: SidebarItemID
        var otherUserTab: SidebarItemID
        var agentTab: SidebarItemID
    }

    private func makeHarness() -> Harness {
        let userProfile = Profile(name: "Personal")
        let agentProfile = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        let userTab = SidebarItem(content: .tab(TabContent(url: URL(string: "https://shared.example/form"))))
        let otherTab = SidebarItem(content: .tab(TabContent(url: URL(string: "https://shared.example/other"))))
        let agentTab = SidebarItem(content: .tab(TabContent(url: URL(string: "https://agent.example/"))))
        let personal = Space(title: "Personal", profileID: userProfile.id,
                             unpinned: [userTab, otherTab], content: [ContentPane(itemID: userTab.id)])
        let agent = Space(title: "Agent", profileID: agentProfile.id, unpinned: [agentTab])
        let window = Window(spaces: [personal, agent], activeSpaceID: personal.id)
        let workspace = Workspace(profiles: [userProfile, agentProfile], windows: [window])
        let engine = FakeEngine()
        let controller = BrowserController(engine: engine, workspace: workspace, windowID: window.id)
        controller.agentDidOpenSession(.init(id: "session-a", name: "A", profileID: agentProfile.id))
        controller.agentDidOpenSession(.init(id: "session-b", name: "B", profileID: agentProfile.id))
        return Harness(controller: controller, engine: engine, userTab: userTab.id,
                       otherUserTab: otherTab.id, agentTab: agentTab.id)
    }

    private func shareAndRead(_ harness: Harness) async throws -> FakeEngineTab {
        let controller = harness.controller
        controller.shareTab(harness.userTab, with: "session-a", goal: "Prepare the form")
        let tab = try #require(controller.tab(for: harness.userTab) as? FakeEngineTab)
        tab.pageText = "A shared form"
        let context = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "get_page_text",
                                                              itemID: harness.userTab)
        _ = try await AgentOperationContext.$current.withValue(context) {
            try await controller.agentPageText(itemID: harness.userTab, maxBytes: 1_024, timeout: .seconds(1))
        }
        tab.elementBoxSlots = [.init(found: true, role: "textbox", box: .init(x: 10, y: 10, width: 100, height: 20))]
        return tab
    }

    @Test("sharing one personal tab does not expose another tab or another session")
    func sharedTabScopeDoesNotExpand() async throws {
        let harness = makeHarness()
        _ = try await shareAndRead(harness)
        let controller = harness.controller
        #expect(throws: CooperationError.foreignSession) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session-b", tool: "get_page_text", itemID: harness.userTab)
        }
        let other = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "get_page_text", itemID: harness.otherUserTab)
        #expect(other.authorizedProfileID == nil, "the selected tab grant is never a profile grant")
        await #expect(throws: AgentPageReadError.foreignItem(harness.otherUserTab)) {
            try await AgentOperationContext.$current.withValue(other) {
                try await controller.agentPageText(itemID: harness.otherUserTab, maxBytes: 1_024, timeout: .seconds(1))
            }
        }
        #expect(controller.agentCooperationSnapshot(sessionID: "session-b").sharedTabs.isEmpty)
    }

    @Test("takeover revokes pending page reads and requires a fresh read after handback")
    func takeoverInvalidatesReadAndResumeAuthority() async throws {
        let harness = makeHarness()
        _ = try await shareAndRead(harness)
        let controller = harness.controller
        let before = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "get_page_text", itemID: harness.userTab)
        controller.takeOverTab(harness.userTab)
        await #expect(throws: CooperationError.staleAuthority) {
            try await AgentOperationContext.$current.withValue(before) {
                try await controller.agentPageText(itemID: harness.userTab, maxBytes: 1_024, timeout: .seconds(1))
            }
        }
        #expect(throws: CooperationError.takenOver) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "get_page_text", itemID: harness.userTab)
        }
        controller.resumeSharedTab(harness.userTab)
        #expect(throws: CooperationError.freshReadRequired) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "click", itemID: harness.userTab)
        }
        let fresh = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "get_page_text", itemID: harness.userTab)
        _ = try await AgentOperationContext.$current.withValue(fresh) {
            try await controller.agentPageText(itemID: harness.userTab, maxBytes: 1_024, timeout: .seconds(1))
        }
        #expect(throws: Never.self) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "click", itemID: harness.userTab)
        }
    }

    /// WS-U3: a read that is *already waiting* when authority moves keeps its data and says so,
    /// rather than throwing `staleAuthority` and discarding a call that waited.
    @Test("a takeover during a page read returns the data with stale_authority set")
    func takeoverDuringPageReadReturnsLeasedData() async throws {
        let harness = makeHarness()
        _ = try await shareAndRead(harness)
        let controller = harness.controller
        let tab = try #require(controller.tab(for: harness.userTab) as? FakeEngineTab)
        tab.pageTextRead = {
            controller.takeOverTab(harness.userTab)
            return EnginePageText(text: "late answer", isTruncated: false, mutationGen: 7)
        }
        let context = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "get_page_text", itemID: harness.userTab)
        let read = try await AgentOperationContext.$current.withValue(context) {
            try await controller.agentPageText(itemID: harness.userTab, maxBytes: 1_024, timeout: .seconds(1))
        }
        #expect(read.text.contains("late answer"))
        #expect(read.staleAuthority)
        // The lease never launders into authority: after a takeover the tab stays person-held.
        #expect(throws: CooperationError.takenOver) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "click", itemID: harness.userTab)
        }
    }

    /// WS-U3 sibling: a navigation during the read flags `document_changed` rather than discarding.
    @Test("a document replacement during a page read returns the data with document_changed set")
    func documentReplacementDuringPageReadFlagsChanged() async throws {
        let harness = makeHarness()
        _ = try await shareAndRead(harness)
        let controller = harness.controller
        let tab = try #require(controller.tab(for: harness.userTab) as? FakeEngineTab)
        tab.pageTextRead = {
            tab.documentVersion &+= 1
            return EnginePageText(text: "old document", isTruncated: false, mutationGen: 7)
        }
        let context = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "get_page_text", itemID: harness.userTab)
        let read = try await AgentOperationContext.$current.withValue(context) {
            try await controller.agentPageText(itemID: harness.userTab, maxBytes: 1_024, timeout: .seconds(1))
        }
        #expect(read.documentChanged)
    }

    /// WS-U3: the fresh-read requirement survives a leased read. A read that started before a
    /// takeover and ended after it must not clear `needsFreshRead` for the next write.
    @Test("a leased read does not clear the fresh-read requirement")
    func leasedReadKeepsFreshReadRequirement() async throws {
        let harness = makeHarness()
        _ = try await shareAndRead(harness)
        let controller = harness.controller
        let tab = try #require(controller.tab(for: harness.userTab) as? FakeEngineTab)
        tab.pageTextRead = {
            controller.takeOverTab(harness.userTab)
            controller.resumeSharedTab(harness.userTab)
            return EnginePageText(text: "mid-takeover", isTruncated: false, mutationGen: 7)
        }
        let context = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "get_page_text", itemID: harness.userTab)
        let read = try await AgentOperationContext.$current.withValue(context) {
            try await controller.agentPageText(itemID: harness.userTab, maxBytes: 1_024, timeout: .seconds(1))
        }
        #expect(read.staleAuthority)
        #expect(controller.agentCooperationSnapshot(sessionID: "session-a").sharedTabs.first?.needsFreshRead == true)
    }

    @Test("pause blocks new page operations while cooperation state stays readable")
    func pauseEnforcesControllerAccess() async throws {
        let harness = makeHarness()
        _ = try await shareAndRead(harness)
        let controller = harness.controller
        controller.pauseAgents()
        for tool in ["get_page_text", "click", "type_text", "navigate", "open_tab"] {
            #expect(throws: CooperationError.paused) {
                _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: tool,
                                                           itemID: tool == "open_tab" ? nil : harness.userTab)
            }
        }
        #expect(throws: Never.self) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "get_cooperation", itemID: nil)
        }
        #expect(controller.agentCooperationSnapshot(sessionID: "session-a").isPaused)
    }

    @Test("a restored agent tab gains one writer when the first session tries to change it")
    func restoredAgentTabHasOneWriter() throws {
        let harness = makeHarness()
        let controller = harness.controller
        _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "get_page_text", itemID: harness.agentTab)
        _ = try controller.agentAuthorizeOperation(sessionID: "session-b", tool: "get_page_text", itemID: harness.agentTab)
        _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "navigate", itemID: harness.agentTab)
        #expect(throws: CooperationError.foreignSession) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session-b", tool: "navigate", itemID: harness.agentTab)
        }
    }

    @Test("takeover during element rederivation prevents the click from reaching the engine")
    func takeoverWhileElementIsBeingRead() async throws {
        let harness = makeHarness()
        let tab = try await shareAndRead(harness)
        let controller = harness.controller
        let context = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "click", itemID: harness.userTab)
        tab.beforeElementBoxResponse = { controller.takeOverTab(harness.userTab) }
        await #expect(throws: CooperationError.staleAuthority) {
            try await AgentOperationContext.$current.withValue(context) {
                try await controller.agentClick(itemID: harness.userTab, handle: "eh_1", clickCount: 1)
            }
        }
        #expect(!tab.calls.contains { if case .sendClick = $0 { return true }; return false })
    }

    @Test("same-origin document replacement invalidates an operation authorized for the old page")
    func sameOriginNavigationInvalidatesOldDocument() async throws {
        let harness = makeHarness()
        let tab = try await shareAndRead(harness)
        let controller = harness.controller
        let context = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "click", itemID: harness.userTab)
        controller.engineTab(tab, didUpdate: .init(url: URL(string: "https://shared.example/replaced"), isLoading: true))
        await #expect(throws: CooperationError.staleAuthority) {
            try await AgentOperationContext.$current.withValue(context) {
                try await controller.agentClick(itemID: harness.userTab, handle: "eh_1", clickCount: 1)
            }
        }
        #expect(controller.agentCooperationSnapshot(sessionID: "session-a").sharedTabs.first?.needsFreshRead == true)
    }

    @Test("submission is metadata: it leaves the agent's authority over the submitted tabs alone")
    func submissionDoesNotTakeThePageAway() async throws {
        let harness = makeHarness()
        _ = try await shareAndRead(harness)
        let controller = harness.controller
        let shared = try controller.agentSubmitWork(
            sessionID: "session-a", id: nil,
            title: "Form prepared", summary: "Ready for your review", tabIDs: [harness.userTab]
        )
        // The claim did not take the shared page: a click is still authorized, and the metadata the
        // broker reports says the same thing the enforcement does.
        _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "click", itemID: harness.userTab)
        #expect(try wireAuthority(controller, harness.userTab)["state"] as? String == "shared")
        #expect(try wireAuthority(controller, harness.userTab)["can_write"] as? Bool == true)

        // An agent-space tab went through `keptAgentTabs` before this; the metadata verb must not be
        // a way for the agent to strip its own authority there either.
        let own = try controller.agentSubmitWork(
            sessionID: "session-a", id: nil,
            title: "Own tab", summary: "Ready", tabIDs: [harness.agentTab]
        )
        _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "open_tab", itemID: harness.agentTab)

        // Requesting changes must leave the agent able to make them — the failure the old takeover
        // produced.
        controller.reviewWork(shared, decision: .requestChanges, comment: "Revise the form")
        _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "click", itemID: harness.userTab)
        controller.reviewWork(own, decision: .requestChanges, comment: "Revise the tab")
        _ = try controller.agentAuthorizeOperation(sessionID: "session-a", tool: "open_tab", itemID: harness.agentTab)
    }

    @Test("an agent page cannot use a popup to open a tab in the person's profile")
    func popupCannotEscapeIntoPersonalSpace() throws {
        let harness = makeHarness()
        let controller = harness.controller
        let tab = try #require(controller.makeTab(for: harness.agentTab, in: NSView(), bounds: .zero))
        let before = controller.workspace.allItems.map(\.id)
        let activeSpace = controller.activeSpace?.id
        let handled = controller.engineTab(tab, didRequestNewTab: .init(
            url: URL(string: "https://agent-selected.example/"), disposition: .newWindow))
        #expect(!handled)
        #expect(controller.workspace.allItems.map(\.id) == before)
        #expect(controller.activeSpace?.id == activeSpace)
    }

    @Test("an agent-controlled shared page cannot bypass download authority through a click")
    func downloadNeedsPersonControl() async throws {
        let harness = makeHarness()
        let tab = try await shareAndRead(harness)
        let controller = harness.controller
        let download = EngineDownload(id: 77, url: URL(string: "https://shared.example/export"),
                                      suggestedName: "export.csv")
        #expect(controller.engineTab(tab, decideDownload: download) == .deny)
        #expect(controller.downloads.items.isEmpty)
    }
    @Test("a replaced agent document cannot receive an action resolved from its predecessor")
    func agentDocumentChangeRejectsOldElementResponse() async throws {
        let harness = makeHarness()
        _ = harness.controller.ensureTab(for: harness.agentTab)
        let tab = try #require(harness.controller.tab(for: harness.agentTab) as? FakeEngineTab)
        tab.elementBoxSlots = [.init(found: true, role: "button", box: .init(x: 0, y: 0, width: 20, height: 20))]
        let context = try harness.controller.agentAuthorizeOperation(sessionID: "session-a", tool: "click", itemID: harness.agentTab)
        tab.beforeElementBoxResponse = { tab.documentVersion += 1 }
        await #expect(throws: CooperationError.staleAuthority) {
            try await AgentOperationContext.$current.withValue(context) {
                try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_old", clickCount: 1)
            }
        }
        #expect(!tab.calls.contains { if case .sendClick = $0 { return true }; return false })
    }

    @Test("a page read that spans a same-document route change is refused")
    func sameDocumentRouteChangeRejectsAnInFlightRead() async throws {
        let harness = makeHarness()
        _ = harness.controller.ensureTab(for: harness.agentTab)
        let tab = try #require(harness.controller.tab(for: harness.agentTab) as? FakeEngineTab)
        let context = try harness.controller.agentAuthorizeOperation(
            sessionID: "session-a", tool: "get_page_text", itemID: harness.agentTab
        )
        // A pushState between issuing the read and its answer returning: the DOM is the same
        // document, the address is not. Accepting the answer would attach /a's text to /b.
        tab.pageTextRead = {
            tab.state.url = URL(string: "https://agent.example/checkout")!
            return .init(text: "Before the route", isTruncated: false)
        }
        await #expect(throws: CooperationError.staleAuthority) {
            try await AgentOperationContext.$current.withValue(context) {
                try await harness.controller.agentPageText(
                    itemID: harness.agentTab, maxBytes: 1_024, timeout: .seconds(1)
                )
            }
        }
        #expect(tab.documentVersion == 0, "the refusal is about the address, not a new document")
    }

    @Test("the agent surface is a sidebar section, so it does not swallow page clicks")
    func sidebarAgentSurfaceDoesNotBlockPageClicks() async throws {
        let harness = makeHarness()
        let tab = try await shareAndRead(harness)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        tab.view.frame = .init(x: 0, y: 0, width: 500, height: 400)
        window.contentView?.addSubview(tab.view)
        let point = tab.view.convert(NSPoint(x: 100, y: 100), to: nil)
        // Open the surface first: it used to be a modal card that made page clicks inert. As a
        // sidebar section it must leave the page alone, so the click still reaches the handover rule.
        harness.controller.isCooperationPresented = true
        harness.controller.activatePane(at: point, in: window)
        // A click is a *request* to take over, not the handover itself: the agent keeps the page and
        // the surface says what the next click does.
        #expect(harness.controller.cooperation.sharedTabs[harness.userTab]?.control == .agent)
        #expect(harness.controller.pendingTakeoverItemID == harness.userTab)
        harness.controller.activatePane(at: point, in: window)
        #expect(harness.controller.cooperation.sharedTabs[harness.userTab]?.control == .person)
        #expect(harness.controller.pendingTakeoverItemID == nil)
    }

    @Test("Escape keeps the agent working instead of taking the tab")
    func escapeKeepsTheAgentWorking() async throws {
        let harness = makeHarness()
        _ = try await shareAndRead(harness)
        harness.controller.requestTakeover(of: harness.userTab)
        #expect(harness.controller.pendingTakeoverItemID == harness.userTab)

        #expect(harness.controller.dismissTopmostOverlay())
        #expect(harness.controller.pendingTakeoverItemID == nil)
        #expect(harness.controller.cooperation.sharedTabs[harness.userTab]?.control == .agent)
    }

    @Test("a read-only tab that no agent is driving takes no arming at all")
    func requestTakeoverIgnoresUnsharedTabs() throws {
        let harness = makeHarness()
        harness.controller.requestTakeover(of: harness.userTab)
        #expect(harness.controller.pendingTakeoverItemID == nil)
        harness.controller.confirmTakeover()          // no armed tab: must be a no-op
        #expect(harness.controller.pendingTakeoverItemID == nil)
        #expect(harness.controller.cooperation.sharedTabs[harness.userTab] == nil)
    }

    @Test("revealing prepared background work preserves the browser and its live document")
    func revealingBackgroundWorkDoesNotReloadIt() async throws {
        let harness = makeHarness()
        let id = try harness.controller.agentOpenTab(url: URL(string: "https://agent.example/form"), spaceID: nil)
        harness.controller.agentAttributeTab(id, toSession: "session-a")
        let original = try #require(harness.controller.tab(for: id) as? FakeEngineTab)
        original.pageText = "Prepared form with unsaved edits"
        let count = harness.engine.createdTabs.count
        let adopted = harness.controller.makeTab(for: id, in: NSView(), bounds: .init(x: 0, y: 0, width: 600, height: 400))
        #expect(adopted === original)
        #expect(harness.engine.createdTabs.count == count)
        #expect(!original.calls.contains(.close))
        let page = try await harness.controller.agentPageText(itemID: id, maxBytes: 1_024, timeout: .seconds(1))
        #expect(page.text == "Prepared form with unsaved edits")
        harness.controller.keepAgentTab(id)
        harness.controller.agentReclaimTabs(sessionID: "session-a")
        #expect(harness.controller.tab(for: id) === original)
    }

    private func wireAuthority(_ controller: BrowserController, _ tab: SidebarItemID,
                               session: String = "session-a") throws -> [String: Any] {
        let encoded = try JSONEncoder().encode(controller.agentCooperationSnapshot(sessionID: session))
        let root = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let tabs = try #require(root["tabs"] as? [String: Any])
        return try #require(tabs[tab.rawValue] as? [String: Any])
    }

    @Test("cooperation metadata distinguishes owned, other-session and person control without granting it")
    func authorityMetadataTracksActualControl() throws {
        let h = makeHarness(), c = h.controller
        #expect(try wireAuthority(c, h.agentTab)["state"] as? String == "unclaimed")
        c.agentAttributeTab(h.agentTab, toSession: "session-a")
        #expect(try wireAuthority(c, h.agentTab)["state"] as? String == "owned")
        #expect(try wireAuthority(c, h.agentTab, session: "session-b")["state"] as? String == "other-session")
        c.takeOverTab(h.agentTab)
        #expect(try wireAuthority(c, h.agentTab)["state"] as? String == "person")
        #expect(try wireAuthority(c, h.agentTab)["can_write"] as? Bool == false)
        c.agentDetachSession(sessionID: "session-a")
        #expect(try wireAuthority(c, h.agentTab, session: "session-b")["state"] as? String == "person")
        #expect(throws: CooperationError.takenOver) {
            _ = try c.agentAuthorizeOperation(sessionID: "session-b", tool: "set_field", itemID: h.agentTab)
        }
        c.handAgentTabBack(h.agentTab)
        #expect(try wireAuthority(c, h.agentTab, session: "session-b")["state"] as? String == "unclaimed")
    }

    @Test("handing back a shared tab with a note exposes it to the agent and clears it on the next takeover")
    func sharedHandbackCarriesNote() async throws {
        let harness = makeHarness()
        _ = try await shareAndRead(harness)
        let controller = harness.controller
        controller.takeOverTab(harness.userTab)
        #expect(controller.handbackTarget(for: harness.userTab) != nil)
        controller.handBackTab(harness.userTab, note: "I signed in. Continue.")
        let shared = try #require(controller.agentCooperationSnapshot(sessionID: "session-a").sharedTabs.first)
        #expect(shared.handbackNote == "I signed in. Continue.")
        #expect(try wireAuthority(controller, harness.userTab)["handback_note"] as? String == "I signed in. Continue.")
        let encoded = try JSONEncoder().encode(controller.agentCooperationSnapshot(sessionID: "session-a"))
        let root = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let sharedTabs = try #require(root["sharedTabs"] as? [[String: Any]])
        #expect(sharedTabs.first?["handback_note"] as? String == "I signed in. Continue.")
        controller.takeOverTab(harness.userTab)
        #expect(controller.agentCooperationSnapshot(sessionID: "session-a").sharedTabs.first?.handbackNote == nil)
    }

    @Test("handing back answers a waiting question on that tab with the person's note")
    func handbackAnswersWaitingQuestion() async throws {
        let harness = makeHarness()
        _ = try await shareAndRead(harness)
        let controller = harness.controller
        controller.takeOverTab(harness.userTab)
        let request = AgentRequest(kind: .question, prompt: "Which account?", sessionID: "session-a",
                                   tabID: harness.userTab)
        let task = Task { @MainActor in await controller.agentRequests(request) }
        for _ in 0..<10_000 {
            if !controller.agentActivity.pendingRequests.isEmpty { break }
            await Task.yield()
        }
        #expect(controller.handbackTarget(for: harness.userTab)?.pendingQuestion == "Which account?")
        controller.handBackTab(harness.userTab, note: "Use the work account")
        let reply = await task.value
        #expect(reply == .answer("Use the work account"))
        #expect(controller.agentActivity.pendingRequests.isEmpty)
    }

    @Test("handing back an agent-space tab carries the note in per-tab authority")
    func heldTabHandbackCarriesNote() throws {
        let harness = makeHarness()
        let controller = harness.controller
        controller.agentAttributeTab(harness.agentTab, toSession: "session-a")
        controller.takeOverTab(harness.agentTab)
        #expect(controller.handbackTarget(for: harness.agentTab) != nil)
        controller.handBackTab(harness.agentTab, note: "The form is ready")
        let authority = try wireAuthority(controller, harness.agentTab)
        #expect(authority["state"] as? String == "unclaimed")
        #expect(authority["handback_note"] as? String == "The form is ready")
        #expect(try wireAuthority(controller, harness.agentTab, session: "session-b")["handback_note"] == nil,
                "a note addressed to one agent is not exposed to another")
        controller.takeOverTab(harness.agentTab)
        #expect(try wireAuthority(controller, harness.agentTab)["handback_note"] == nil)
    }

    @Test("a handback note is trimmed and bounded without splitting a character")
    func handbackNoteIsBounded() {
        #expect(CooperationModel.boundedNote("  signed in  ") == "signed in")
        let bounded = CooperationModel.boundedNote(String(repeating: "🦀", count: 1_000))
        #expect(bounded.utf8.count <= CooperationModel.handbackNoteLimit)
        #expect(bounded.allSatisfy { $0 == "🦀" })
    }

    @Test("cooperation diagnostics expose only this recipient's personal shares and preserve fresh-read/pause rules")
    func authorityMetadataIsScopedAndExplainsRestrictions() throws {
        let h = makeHarness(), c = h.controller
        c.shareTab(h.userTab, with: "session-a", goal: "A private task")
        let own = try wireAuthority(c, h.userTab)
        #expect(own["state"] as? String == "shared")
        #expect(own["reason"] as? String == "fresh_read_required")
        #expect(own["can_read"] as? Bool == true)
        #expect(own["can_write"] as? Bool == false)
        let other = try JSONSerialization.jsonObject(with: JSONEncoder().encode(c.agentCooperationSnapshot(sessionID: "session-b"))) as? [String: Any]
        let tabs = try #require(other?["tabs"] as? [String: Any])
        #expect(tabs[h.userTab.rawValue] == nil && tabs[h.otherUserTab.rawValue] == nil)
        c.pauseAgents()
        #expect(try wireAuthority(c, h.agentTab)["reason"] as? String == "paused")
        #expect(try wireAuthority(c, h.agentTab)["can_read"] as? Bool == false)
    }

    @Test("a share left by a disconnected session has an explicit diagnostic reason")
    func endedSharingSessionIsIdentifiable() throws {
        let h = makeHarness(), c = h.controller
        c.shareTab(h.agentTab, with: "session-a", goal: "Batch")
        c.agentCooperationSessionEnded(sessionID: "session-a")
        c.agentDetachSession(sessionID: "session-a")
        c.agentDidCloseSession(id: "session-a")
        let state = try wireAuthority(c, h.agentTab, session: "session-b")
        #expect(state["state"] as? String == "other-session")
        #expect(state["reason"] as? String == "sharing_session_ended")
        #expect(state["can_write"] as? Bool == false)
    }

    @Test("coordinate clicks and field writes claim a single writer just like handle clicks")
    func everyInputClaimsItsSession() throws {
        for tool in ["click", "click_at", "type_text", "fill", "set_field", "press_key", "scroll"] {
            let h = makeHarness(), c = h.controller
            _ = try c.agentAuthorizeOperation(sessionID: "session-a", tool: tool, itemID: h.agentTab)
            #expect(throws: CooperationError.foreignSession) {
                _ = try c.agentAuthorizeOperation(sessionID: "session-b", tool: "get_page_text", itemID: h.agentTab)
            }
        }
    }

}
