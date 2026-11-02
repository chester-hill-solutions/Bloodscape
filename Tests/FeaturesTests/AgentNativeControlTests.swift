import AppKit
import BaseKit
import EngineBridge
import Features
import Testing

@MainActor
@Suite("Native control authority and routing")
struct AgentNativeControlTests {
    private func fixture() throws -> (BrowserController, FakeEngineTab, SidebarItemID) {
        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let profile = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        workspace.profiles.append(profile)
        let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://example.test/"))))
        let space = Space(title: "Agent", profileID: profile.id, unpinned: [item])
        workspace.windows[0].spaces.append(space)
        let engine = FakeEngine()
        let controller = BrowserController(engine: engine, workspace: workspace, windowID: workspace.windows[0].id)
        controller.agentDidOpenSession(.init(id: "session-a", name: "A", profileID: profile.id))
        _ = controller.makeTab(for: item.id, in: NSView(), bounds: .zero)
        return (controller, try #require(engine.createdTabs.last), item.id)
    }

    @Test("a pending dialog can be read and answered once without a DOM read")
    func readsAndResponds() throws {
        let (c, tab, id) = try fixture()
        let dialog = EnginePageDialog(kind: .prompt, message: "Name?", defaultPromptText: "Default")
        tab.pageDialogState = .init(dialog: dialog)
        #expect(try c.agentPageDialog(itemID: id).dialog == dialog)
        #expect(throws: NativeControlError.staleDialog("dlg_old")) {
            try c.agentHandleDialog(itemID: id, dialogID: "dlg_old", accept: true, promptText: nil)
        }
        #expect(throws: NativeControlError.invalidDialogResponse) {
            try c.agentHandleDialog(itemID: id, dialogID: dialog.id, accept: false, promptText: "wrong")
        }
        try c.agentHandleDialog(itemID: id, dialogID: dialog.id, accept: true, promptText: "café 🦀")
        #expect(tab.dialogResponses.count == 1 && tab.dialogResponses[0].2 == "café 🦀")
        #expect(try c.agentPageDialog(itemID: id).dialog == nil)
        #expect(throws: NativeControlError.staleDialog(dialog.id)) {
            try c.agentHandleDialog(itemID: id, dialogID: dialog.id, accept: true, promptText: nil)
        }
    }

    @Test("surfaces name both page dialogs and person-owned controls, and a file chooser blocks work")
    func surfacesCoverPersonOwnedControls() async throws {
        let (c, tab, id) = try fixture()
        let dialog = EnginePageDialog(kind: .alert, message: "One")
        tab.pageDialogState = .init(dialog: dialog)
        let file = EngineNativeSurface(
            id: "ns_file_test", kind: .fileChooser, owner: .person,
            origin: "https://example.test/", detail: "Choose a file", isBlocking: true
        )
        tab.surfaceSlots = [file]

        let surfaces = try c.agentNativeSurfaces(itemID: id)
        #expect(surfaces.map(\.id) == [dialog.id, file.id])
        #expect(surfaces.map(\.owner) == [.agent, .person])

        // The dialog is answered through its own verb; the file chooser is reported as a person's
        // blocking surface rather than a generic timeout.
        await #expect(throws: NativeControlError.dialogOpen(tabID: id, dialogID: dialog.id)) {
            _ = try await c.agentPageText(itemID: id, maxBytes: 1_024, timeout: .seconds(1))
        }
        try c.agentHandleDialog(itemID: id, dialogID: dialog.id, accept: true, promptText: nil)
        await #expect(throws: NativeControlError.surfacePending(
            tabID: id, surfaceID: file.id, kind: .fileChooser, owner: .person
        )) {
            _ = try await c.agentPageText(itemID: id, maxBytes: 1_024, timeout: .seconds(1))
        }

        #expect(try c.agentCancelNativeSurface(itemID: id, surfaceID: file.id))
        #expect(tab.cancelledSurfaces == [file.id])
        #expect(try c.agentNativeSurfaces(itemID: id).isEmpty)
    }

    @Test("the person's waiting list carries a blocking surface and cancels it through the same path")
    func personWaitingList() throws {
        let (c, tab, id) = try fixture()
        let file = EngineNativeSurface(
            id: "ns_file_person", kind: .fileChooser, owner: .person,
            origin: "https://example.test/", detail: "Pick", isBlocking: true
        )
        tab.surfaceSlots = [file]
        let notices = c.pendingNativeSurfaces
        #expect(notices.map(\.itemID) == [id])
        #expect(notices.map(\.action) == ["Choose a file"])
        #expect(c.cancelPendingSurface(try #require(notices.first)))
        #expect(tab.cancelledSurfaces == [file.id])
        #expect(c.pendingNativeSurfaces.isEmpty)
    }

    @Test("cancel_surface refuses a dialog and a surface that is already gone")
    func cancelSurfaceRefusals() throws {
        let (c, tab, id) = try fixture()
        let dialog = EnginePageDialog(kind: .confirm, message: "Continue?")
        tab.pageDialogState = .init(dialog: dialog)
        #expect(throws: NativeControlError.notCancellable(dialog.id)) {
            _ = try c.agentCancelNativeSurface(itemID: id, surfaceID: dialog.id)
        }
        #expect(throws: NativeControlError.staleSurface("ns_missing")) {
            _ = try c.agentCancelNativeSurface(itemID: id, surfaceID: "ns_missing")
        }
        #expect(tab.dialogResponses.isEmpty)
    }

    @Test("a pending native dialog refuses page work immediately with its identity")
    func blocksPageWork() async throws {
        let (c, tab, id) = try fixture()
        let dialog = EnginePageDialog(kind: .alert, message: "Waiting")
        tab.pageDialogState = .init(dialog: dialog)
        await #expect(throws: NativeControlError.dialogOpen(tabID: id, dialogID: dialog.id)) {
            _ = try await c.agentPageText(itemID: id, maxBytes: 1_024, timeout: .seconds(1))
        }
        await #expect(throws: NativeControlError.dialogOpen(tabID: id, dialogID: dialog.id)) {
            _ = try await c.agentSetField(itemID: id, selector: "#field", value: "x", timeout: .seconds(1))
        }
        #expect(tab.requestedFieldWrites.isEmpty)
    }

    @Test("a dialog arriving during a read is identified instead of reported as a generic timeout")
    func dialogDuringRead() async throws {
        let (c, tab, id) = try fixture()
        let dialog = EnginePageDialog(kind: .alert, message: "Arrived during read")
        tab.pageTextRead = { tab.pageDialogState = .init(dialog: dialog); return nil }
        await #expect(throws: NativeControlError.dialogOpen(tabID: id, dialogID: dialog.id)) {
            _ = try await c.agentPageText(itemID: id, maxBytes: 1024, timeout: .seconds(1))
        }
    }

    @Test("person takeover invalidates dialog response authority")
    func takeoverWins() throws {
        let (c, tab, id) = try fixture()
        c.agentAttributeTab(id, toSession: "session-a")
        let dialog = EnginePageDialog(kind: .confirm, message: "Continue?")
        tab.pageDialogState = .init(dialog: dialog)
        let context = try c.agentAuthorizeOperation(sessionID: "session-a", tool: "handle_dialog", itemID: id)
        c.takeOverTab(id)
        #expect(throws: CooperationError.takenOver) {
            try AgentOperationContext.$current.withValue(context) {
                try c.agentHandleDialog(itemID: id, dialogID: dialog.id, accept: true, promptText: nil)
            }
        }
        #expect(tab.dialogResponses.isEmpty)
    }

    @Test("reading a handed-back dialog allows its response and requires a page read afterward")
    func dialogHandoff() throws {
        let (c, tab, id) = try fixture()
        c.shareTab(id, with: "session-a", goal: "Continue")
        let dialog = EnginePageDialog(kind: .confirm, message: "Continue?")
        tab.pageDialogState = .init(dialog: dialog)
        let read = try c.agentAuthorizeOperation(sessionID: "session-a", tool: "get_dialog", itemID: id)
        _ = try AgentOperationContext.$current.withValue(read) { try c.agentPageDialog(itemID: id) }
        let write = try c.agentAuthorizeOperation(sessionID: "session-a", tool: "handle_dialog", itemID: id)
        try AgentOperationContext.$current.withValue(write) {
            try c.agentHandleDialog(itemID: id, dialogID: dialog.id, accept: false, promptText: nil)
        }
        #expect(throws: CooperationError.freshReadRequired) {
            _ = try c.agentAuthorizeOperation(sessionID: "session-a", tool: "click", itemID: id)
        }
    }

    @Test("native pickers refuse pointer/key input while custom ARIA comboboxes retain clicks")
    func pickerRouting() async throws {
        for kind in ["select", "file", "color", "date"] {
            let (c, tab, id) = try fixture()
            tab.elementBoxSlots = [.init(found: true, role: "combobox", box: .init(x: 0, y: 0, width: 100, height: 20), nativeControl: kind)]
            await #expect(throws: NativeControlError.picker(kind)) { _ = try await c.agentClick(itemID: id, handle: "eh_1", clickCount: 1) }
            #expect(!tab.calls.contains { if case .sendClick = $0 { true } else { false } })
        }
        let (c, tab, id) = try fixture()
        tab.elementBoxSlots = [.init(found: true, role: "combobox", box: .init(x: 0, y: 0, width: 100, height: 20))]
        _ = try await c.agentClick(itemID: id, handle: "eh_custom", clickCount: 1)
        #expect(tab.calls.contains { if case .sendClick = $0 { true } else { false } })
    }

    @Test("coordinate input cannot bypass native picker routing")
    func pointPickerRouting() async throws {
        let (c, tab, id) = try fixture()
        tab.pointReport = .init(nonce: "test", element: .init(handle: "eh_1", role: "combobox", text: "A", box: .init(x: 0, y: 0, width: 100, height: 20), isEditable: false, nativeControl: "select"))
        await #expect(throws: NativeControlError.picker("select")) { _ = try await c.agentClickAt(itemID: id, point: .init(x: 10, y: 10), clickCount: 1) }
        #expect(!tab.calls.contains { if case .sendClick = $0 { true } else { false } })
    }

    @Test("semantic selection sends no native pointer/keys and rechecks authority after an await")
    func semanticSelection() async throws {
        let (c, tab, id) = try fixture()
        tab.selectReport = .init(status: .selected, value: "b", label: "Bravo", verified: true)
        let request = EngineSelectOptionRequest(target: .selector("#choice"), choice: .label("Bravo"))
        let result = try await c.agentSelectOption(itemID: id, frameID: nil, request: request, timeout: .seconds(1))
        #expect(result.verified && tab.selectRequests.count == 1)
        #expect(!tab.calls.contains { if case .sendClick = $0 { true } else { false } })
        c.agentAttributeTab(id, toSession: "session-a")
        let context = try c.agentAuthorizeOperation(sessionID: "session-a", tool: "select_option", itemID: id)
        tab.beforeSelectResponse = { c.takeOverTab(id) }
        await #expect(throws: CooperationError.takenOver) {
            _ = try await AgentOperationContext.$current.withValue(context) {
                try await c.agentSelectOption(itemID: id, frameID: nil, request: request, timeout: .seconds(1))
            }
        }
    }
}
