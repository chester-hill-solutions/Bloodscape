import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

@MainActor
@Suite("Cooperation authority across the transport")
struct CooperationTransportTests {
    private final class Browser: AgentActionPerforming, AgentCooperationAuthorizing, AgentPageReading, AgentPageActing, AgentNativeControlling {
        var nativeDialog: EnginePageDialog?
        var dialogResponses = 0
        var nativeSurfaceSlots: [EngineNativeSurface] = []
        var cancelledSurfaces: [String] = []
        var selectRequests: [EngineSelectOptionRequest] = []
        func agentPageDialog(itemID: SidebarItemID) throws -> EnginePageDialogState { .init(dialog: nativeDialog) }
        func agentHandleDialog(itemID: SidebarItemID, dialogID: String, accept: Bool, promptText: String?) throws {
            guard nativeDialog?.id == dialogID else { throw NativeControlError.staleDialog(dialogID) }
            nativeDialog = nil; dialogResponses += 1
        }
        func agentNativeSurfaces(itemID: SidebarItemID) throws -> [EngineNativeSurface] {
            (nativeDialog.map { [EngineNativeSurface($0)] } ?? []) + nativeSurfaceSlots
        }
        func agentCancelNativeSurface(itemID: SidebarItemID, surfaceID: String) throws -> Bool {
            guard nativeSurfaceSlots.contains(where: { $0.id == surfaceID }) else {
                throw NativeControlError.staleSurface(surfaceID)
            }
            nativeSurfaceSlots.removeAll { $0.id == surfaceID }
            cancelledSurfaces.append(surfaceID)
            return true
        }
        func agentSelectOption(itemID: SidebarItemID, frameID: String?, request: EngineSelectOptionRequest, timeout: Duration) async throws -> EngineSelectOptionReport {
            selectRequests.append(request)
            return .init(status: .selected, value: "b", label: "Bravo", events: ["input", "change"], verified: true)
        }
        var profile: EngineProfileID?
        var denied = false
        var denial: CooperationError?
        var authorizations = 0
        var authorities: [String: TabAuthoritySnapshot]?
        var contexts: [AgentOperationContext?] = []
        var ended: [String] = []

        func agentAuthorizeOperation(sessionID: String, tool: String, itemID: SidebarItemID?) throws -> AgentOperationContext {
            authorizations += 1
            if let denial { throw denial }
            if denied { throw CooperationError.paused }
            return AgentOperationContext(sessionID: sessionID, tool: tool, itemID: itemID,
                                         authorizedProfileID: profile, generation: 42)
        }
        func agentCooperationSnapshot(sessionID: String) -> CooperationSnapshot {
            CooperationSnapshot(isPaused: denied, sharedTabs: [], tabs: authorities)
        }
        func agentCooperationSessionEnded(sessionID: String) { ended.append(sessionID) }
        func agentClick(itemID: SidebarItemID, handle: String, clickCount: Int) async throws -> AgentPageClick {
            throw AgentPageActionError.unsupported
        }
        func agentTypeText(itemID: SidebarItemID, handle: String, text: String) async throws -> AgentPageTyping {
            throw AgentPageActionError.unsupported
        }
        func agentSetField(itemID: SidebarItemID, selector: String, value: String, timeout: Duration) async throws -> AgentPageFieldWrite {
            .init(selector: selector, tag: "select", type: nil, valueLength: value.utf8.count,
                events: ["input", "change"], verified: true, reason: nil)
        }
        func agentOpenTab(url: URL?, spaceID: SpaceID?) throws -> SidebarItemID {
            contexts.append(AgentOperationContext.current)
            return SidebarItemID(rawValue: "si_created")
        }
        func agentAttributeTab(_ itemID: SidebarItemID, toSession sessionID: String) {}
        func agentReclaimTabs(sessionID: String) {}
        func agentNavigate(itemID: SidebarItemID, to url: URL) throws { contexts.append(AgentOperationContext.current) }
        func agentCloseTab(itemID: SidebarItemID) throws {}
        func agentSetPinned(itemID: SidebarItemID, pinned: Bool) throws {}
        func agentMoveTab(itemID: SidebarItemID, to tier: SidebarTier) throws {}
        func agentReload(itemID: SidebarItemID, ignoringCache: Bool) throws -> AgentNavigationCommand {
            throw AgentActionError.openFailed
        }
        func agentStopLoading(itemID: SidebarItemID) throws -> AgentNavigationCommand {
            throw AgentActionError.openFailed
        }
        func agentGoBack(itemID: SidebarItemID) throws -> AgentNavigationCommand {
            throw AgentActionError.openFailed
        }
        func agentGoForward(itemID: SidebarItemID) throws -> AgentNavigationCommand {
            throw AgentActionError.openFailed
        }
        func agentSetZoom(itemID: SidebarItemID, level: Double) throws -> AgentZoomResult {
            throw AgentActionError.openFailed
        }
        func agentSetPaneWidth(itemID: SidebarItemID, width: PaneWidthMode, customWidth: Double?) throws -> AgentPaneWidthResult {
            throw AgentActionError.openFailed
        }
        func agentRestoreLastClosed() throws -> AgentRestoredTab {
            throw AgentActionError.nothingToRestore
        }
        func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText {
            contexts.append(AgentOperationContext.current)
            await Task.yield()
            contexts.append(AgentOperationContext.current)
            return AgentPageText(text: "Observed page", isTruncated: false, title: "Page", url: "https://example.test")
        }
        func agentDistilledPage(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDistilledPage {
            AgentDistilledPage(title: "", lang: nil, url: nil, headings: [], links: [], nodeCount: 0, isTruncated: false)
        }
        func agentPageElements(itemID: SidebarItemID, maxHandles: Int, timeout: Duration) async throws -> AgentPageElements {
            AgentPageElements(elements: [], isTruncated: false)
        }
        func agentDOMOutline(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDOMOutline {
            AgentDOMOutline(nodes: [], nodeCount: 0, isTruncated: false, title: "Page", url: "https://example.test")
        }
        func agentPageScreenshot(itemID: SidebarItemID, maxPixelSize: Int, timeout: Duration) async throws -> AgentPageScreenshot {
            contexts.append(AgentOperationContext.current)
            await Task.yield()
            contexts.append(AgentOperationContext.current)
            return AgentPageScreenshot(
                png: Data([0x89, 0x50, 0x4E, 0x47]),
                pixelWidth: 4,
                pixelHeight: 2,
                title: "Page",
                url: "https://example.test"
            )
        }
    }

    private func fixture(_ browser: Browser) throws -> (AgentSurfaceHost, AgentSurfaceState, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("coop-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true))
        var agentSpace = Space(title: "Agent", profileID: agentProfile)
        agentSpace.append(SidebarItem(id: SidebarItemID(rawValue: "si_agent"), content: .tab(TabContent(url: nil))), to: .unpinned)
        workspace.windows[0].spaces.append(agentSpace)
        let state = AgentSurfaceState(workspace: workspace,
            history: HistoryStore(fileURL: directory.appendingPathComponent("history.json")),
            downloads: DownloadStore(fileURL: directory.appendingPathComponent("downloads.json")),
            activeWindowID: workspace.windows[0].id)
        let host = AgentSurfaceHost(configuration: .init(supportDirectory: directory,
            socketPath: directory.appendingPathComponent("agent.sock").path, waitForCDPPort: false),
            stateProvider: { state }, actionPerformer: browser, pageReader: browser, pageActor: browser)
        return (host, state, directory)
    }

    private func call(_ host: AgentSurfaceHost, _ name: String, _ arguments: [String: String]) async throws -> String {
        try await Task.detached {
            try host.call(name, arguments: arguments, transport: .stdio, sessionID: "as_cooperation")
        }.value
    }

    @Test("browser-issued context reaches synchronous actions and survives async renderer waits")
    func contextSurvivesActorHops() async throws {
        let browser = Browser()
        let (host, _, directory) = try fixture(browser)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await call(host, "navigate", ["tab_id": "si_agent", "url": "https://example.test"])
        _ = try await call(host, "get_page_text", ["tab_id": "si_agent"])
        #expect(browser.contexts.count == 3)
        #expect(browser.contexts.allSatisfy { $0?.sessionID == "as_cooperation" && $0?.generation == 42 })
        #expect(browser.contexts[0]?.tool == "navigate")
        #expect(browser.contexts[1]?.tool == "get_page_text")
        #expect(browser.contexts[2] == browser.contexts[1])
        #expect(AgentOperationContext.current == nil)
    }

    @Test("a screenshot answers as page content with an image payload")
    func screenshotIsPageContentWithImage() async throws {
        let browser = Browser()
        let (host, _, directory) = try fixture(browser)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await call(host, "navigate", ["tab_id": "si_agent", "url": "https://example.test"])

        let payload = try await call(host, "screenshot", ["tab_id": "si_agent", "max_pixel_size": "1200"])

        let outer = try #require(
            try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]
        )
        #expect(outer["tool"] as? String == "screenshot")
        #expect(outer["provenance"] as? String == "pageContent")
        let innerText = try #require(outer["data"] as? String)
        let inner = try #require(
            try JSONSerialization.jsonObject(with: Data(innerText.utf8)) as? [String: Any]
        )
        #expect(inner["image_base64"] as? String == "iVBORw==", "the pixels travel in the payload")
        #expect(inner["width"] as? Int == 4)
        #expect(inner["height"] as? Int == 2)
    }

    @Test("a person-issued single-tab grant does not widen list_tabs to the personal profile")
    func grantIsOnlyForNamedPage() async throws {
        let browser = Browser()
        let (host, state, directory) = try fixture(browser)
        defer { try? FileManager.default.removeItem(at: directory) }
        browser.profile = state.workspace.defaultProfileID
        let personalTab = try #require(state.workspace.windows[0].spaces[0].allItems.first?.id)
        _ = try await call(host, "get_page_text", ["tab_id": personalTab.rawValue])
        #expect(browser.contexts.count == 2)
        do {
            _ = try await call(host, "list_tabs", ["profile_id": try #require(browser.profile).rawValue])
            Issue.record("A single-tab exception must not allow profile-wide enumeration")
        } catch let error as PolicyDenial {
            guard case .denied = error else { Issue.record("Expected policy denial"); return }
        }
    }

    @Test("pause is enforced before the page reader is reached and audited as a denial")
    func pausePreventsDispatch() async throws {
        let browser = Browser()
        browser.denied = true
        let (host, _, directory) = try fixture(browser)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            _ = try await call(host, "get_page_text", ["tab_id": "si_agent"])
            Issue.record("Paused access must fail")
        } catch let error as CooperationError { #expect(error == .paused) }
        #expect(browser.contexts.isEmpty)
        #expect(AuditLog.load(from: directory.appendingPathComponent("audit.jsonl")).recent(limit: 1).first?.outcome == .denied)
    }

    @Test("a transport call from an ended or uninitialized session cannot mint fresh authority")
    func endedSessionCannotMintAuthority() async throws {
        let browser = Browser()
        let (host, _, directory) = try fixture(browser)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            _ = try await Task.detached {
                try host.call("open_tab", arguments: [:], transport: .stdio,
                              sessionID: "as_ended", requiresInitializedSession: true)
            }.value
            Issue.record("A closed session must not receive a new authority generation")
        } catch let error as ToolCallError { #expect(error == .sessionEnded) }
        #expect(browser.contexts.isEmpty)
    }

    @Test("the stop control closes stdio and revokes its browser authority")
    func disconnectStopsStdio() async throws {
        let browser = Browser()
        let (host, _, directory) = try fixture(browser)
        let reporter = AgentConversationTests.FakeActivityReporter()
        host.activityReporter = reporter
        host.start()
        defer { host.stop(); try? FileManager.default.removeItem(at: directory) }
        let client = try UnixSocketListener.connect(path: directory.appendingPathComponent("agent.sock").path,
                                                     queue: DispatchQueue(label: "cooperation-stop-test"))
        defer { client.close() }
        client.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"Stop test","version":"1"}}}"#)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while reporter.opened.isEmpty, clock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reporter.opened.count == 1)
        #expect(host.disconnectAllAgentClients() == 1)
        #expect(!host.isClientConnected)
        #expect(browser.ended == reporter.opened.map(\.id))
        #expect(host.disconnectAllAgentClients() == 0)
    }

    @Test("a replacement stdio session survives the stopped peer closing later")
    func replacementSurvivesOldPeerClose() async throws {
        let browser = Browser()
        let (host, _, directory) = try fixture(browser)
        let reporter = AgentConversationTests.FakeActivityReporter()
        host.activityReporter = reporter
        host.start()
        defer { host.stop(); try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("agent.sock").path
        let first = try UnixSocketListener.connect(path: path, queue: DispatchQueue(label: "cooperation-old-peer"))
        defer { first.close() }
        first.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"First","version":"1"}}}"#)
        let clock = ContinuousClock()
        var deadline = clock.now.advanced(by: .seconds(2))
        while reporter.opened.count < 1, clock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reporter.opened.count == 1)
        #expect(host.disconnectAllAgentClients() == 1)
        let replacement = try UnixSocketListener.connect(path: path, queue: DispatchQueue(label: "cooperation-new-peer"))
        defer { replacement.close() }
        replacement.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"Replacement","version":"1"}}}"#)
        deadline = clock.now.advanced(by: .seconds(2))
        while reporter.opened.count < 2, clock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reporter.opened.count == 2)
        first.close()
        try await Task.sleep(for: .milliseconds(20))
        #expect(host.isClientConnected)
        #expect(host.liveAgentSessionCount == 1)
        let firstSessionID = try #require(reporter.opened.first).id
        #expect(reporter.closed == [firstSessionID])
        #expect(host.disconnectAllAgentClients() == 1)
        #expect(!host.isClientConnected)
    }
    private func payload(_ wire: String) throws -> [String: Any] {
        let envelope = try #require(JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [String: Any])
        let text = try #require(envelope["data"] as? String)
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test("cooperation, list_tabs and get_tab report the same authority and identify a blocked tab")
    func authoritySurvivesTheWire() async throws {
        let browser = Browser()
        browser.authorities = ["si_agent": .init(state: .owned, reason: "session_owned", canRead: true, canWrite: true)]
        let (host, _, directory) = try fixture(browser)
        let reporter = AgentConversationTests.FakeActivityReporter()
        host.activityReporter = reporter
        defer { try? FileManager.default.removeItem(at: directory) }
        let cooperation = try payload(try await call(host, "get_cooperation", [:]))
        let tabs = try #require(cooperation["tabs"] as? [String: Any])
        #expect((tabs["si_agent"] as? [String: Any])?["state"] as? String == "owned")
        let listed = try payload(try await call(host, "list_tabs", [:]))
        let entries = try #require(listed["tabs"] as? [[String: Any]])
        #expect((entries.first?["authority"] as? [String: Any])?["state"] as? String == "owned")
        let one = try payload(try await call(host, "get_tab", ["tab_id": "si_agent"]))
        #expect(((one["tab"] as? [String: Any])?["authority"] as? [String: Any])?["can_write"] as? Bool == true)
        browser.authorities = ["si_agent": .init(state: .person, reason: "person_takeover", canRead: false, canWrite: false)]
        browser.denial = .takenOver
        do {
            _ = try await call(host, "get_tab", ["tab_id": "si_agent"])
            Issue.record("Person control must still refuse the read")
        } catch {
            let message = String(describing: error)
            #expect(message.contains("si_agent") && message.contains("person_takeover"))
        }
        #expect(reporter.ended.last?.outcome == .denied, "A control refusal must remain blocked in the person's activity list")
    }

    @Test("observer metadata never promises writing and denied writes never invoke authority acquisition")
    func observerAuthorityIsReadOnly() async throws {
        let browser = Browser()
        browser.authorities = ["si_agent": .init(state: .unclaimed, reason: "available_agent_tab", canRead: true, canWrite: true)]
        let (host, _, directory) = try fixture(browser)
        defer { try? FileManager.default.removeItem(at: directory) }
        let listed = try await Task.detached {
            try host.call("list_tabs", arguments: [:], transport: .stdio, sessionID: "as_readonly", readOnly: true)
        }.value
        let entries = try #require(payload(listed)["tabs"] as? [[String: Any]])
        #expect((entries.first?["authority"] as? [String: Any])?["can_write"] as? Bool == false)
        let cooperation = try await Task.detached {
            try host.call("get_cooperation", arguments: [:], transport: .stdio, sessionID: "as_readonly", readOnly: true)
        }.value
        let tabs = try #require(payload(cooperation)["tabs"] as? [String: [String: Any]])
        #expect(tabs["si_agent"]?["can_write"] as? Bool == false)
        #expect(tabs["si_agent"]?["reason"] as? String == "read_only_grant")
        let before = browser.authorizations
        await #expect(throws: PolicyDenial.self) {
            _ = try await Task.detached {
                try host.call("set_field", arguments: ["tab_id": "si_agent", "selector": "#field", "value": "x"],
                    transport: .stdio, sessionID: "as_readonly", readOnly: true)
            }.value
        }
        #expect(browser.authorizations == before)
    }

    @Test("field read-back verification explicitly excludes website persistence")
    func fieldVerificationIsElementOnly() async throws {
        let browser = Browser()
        let (host, _, directory) = try fixture(browser)
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = try payload(try await call(host, "set_field", ["tab_id": "si_agent", "selector": "#response", "value": "yes"]))
        #expect(result["verified"] as? Bool == true)
        #expect(result["verification_scope"] as? String == "element_value")
    }

    @Test("native tools enforce unambiguous bounded arguments and explicit consent")
    func nativeToolContracts() {
        #expect(PolicyEngine.capability(forTool: "get_dialog") == .readPage)
        #expect(PolicyEngine.capability(forTool: "handle_dialog") == .actPage)
        #expect(PolicyEngine.capability(forTool: "select_option") == .actPage)
        #expect(ToolCatalog.validate("select_option", arguments: ["tab_id":"si_1","selector":"#s","value":""]) == .success(["tab_id":"si_1","selector":"#s","value":"","diff":"summary"]))
        for arguments in [["tab_id":"si_1","selector":"#s","handle":"eh_1","label":"A"],
                          ["tab_id":"si_1","selector":"#s","label":"A","value":"a"],
                          ["tab_id":"si_1","selector":"#s"],
                          ["tab_id":"si_1","selector":"#s","label":String(repeating:"🦀",count:1025)]] {
            guard case .failure = ToolCatalog.validate("select_option", arguments: arguments) else { Issue.record("Invalid select request accepted"); continue }
        }
        for arguments in [["tab_id":"si_1","dialog_id":"dlg_1"],
                          ["tab_id":"si_1","dialog_id":"si_1","accept":"true"],
                          ["tab_id":"si_1","dialog_id":"dlg_1","accept":"false","prompt_text":"ignored"]] {
            guard case .failure = ToolCatalog.validate("handle_dialog", arguments: arguments) else { Issue.record("Invalid dialog response accepted"); continue }
        }
    }

    @Test("dialog identity and element-only selection verification survive dispatch")
    func nativeControlsSurviveWire() async throws {
        let browser = Browser()
        let dialog = EnginePageDialog(kind: .prompt, message: "Page request", defaultPromptText: "Default")
        browser.nativeDialog = dialog
        let (host, _, directory) = try fixture(browser)
        defer { try? FileManager.default.removeItem(at: directory) }
        let state = try payload(try await call(host, "get_dialog", ["tab_id":"si_agent"]))
        #expect((state["dialog"] as? [String:Any])?["id"] as? String == dialog.id)
        _ = try await call(host, "handle_dialog", ["tab_id":"si_agent","dialog_id":dialog.id,"accept":"true","prompt_text":"café 🦀"])
        #expect(browser.dialogResponses == 1)
        let empty = try payload(try await call(host, "get_dialog", ["tab_id":"si_agent"]))
        #expect(empty["dialog"] is NSNull)
        let selected = try payload(try await call(host, "select_option", ["tab_id":"si_agent","handle":"eh_1","label":"Bravo"]))
        #expect(selected["verification_scope"] as? String == "element_selection")
        #expect((selected["selection"] as? [String:Any])?["verified"] as? Bool == true)
        #expect(browser.selectRequests == [.init(target:.handle("eh_1"),choice:.label("Bravo"))])
    }

    @Test("the surface list crosses the wire and cancel_surface is refused to observers")
    func surfacesSurviveWire() async throws {
        let browser = Browser()
        let file = EngineNativeSurface(
            id: "ns_file_wire", kind: .fileChooser, owner: .person,
            origin: "https://example.test/", detail: "Pick", isBlocking: true
        )
        browser.nativeSurfaceSlots = [file]
        let (host, _, directory) = try fixture(browser)
        defer { try? FileManager.default.removeItem(at: directory) }

        let listed = try payload(try await call(host, "get_surfaces", ["tab_id": "si_agent"]))
        #expect(listed["count"] as? Int == 1)
        let rows = try #require(listed["surfaces"] as? [[String: Any]])
        #expect(rows.first?["id"] as? String == file.id)
        #expect(rows.first?["owner"] as? String == "person")
        #expect(rows.first?["is_blocking"] as? Bool == true)

        let cancelled = try payload(try await call(
            host, "cancel_surface", ["tab_id": "si_agent", "surface_id": file.id]
        ))
        #expect(cancelled["cancelled"] as? Bool == true)
        #expect(browser.cancelledSurfaces == [file.id])
        let clear = try payload(try await call(host, "get_surfaces", ["tab_id": "si_agent"]))
        #expect(clear["count"] as? Int == 0)

        browser.nativeSurfaceSlots = [file]
        await #expect(throws: PolicyDenial.self) {
            _ = try await Task.detached {
                try host.call("cancel_surface", arguments: ["tab_id": "si_agent", "surface_id": file.id],
                              transport: .stdio, sessionID: "as_observer", readOnly: true)
            }.value
        }
        #expect(browser.cancelledSurfaces == [file.id])
    }

    @Test("observer native writes are refused before authorizing ownership or resolving a dialog")
    func observerCannotUseNativeActions() async throws {
        let browser = Browser()
        let dialog = EnginePageDialog(kind: .confirm, message: "Continue?")
        browser.nativeDialog = dialog
        let (host, _, directory) = try fixture(browser)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (tool, args) in [("handle_dialog",["tab_id":"si_agent","dialog_id":dialog.id,"accept":"true"]),
                             ("select_option",["tab_id":"si_agent","selector":"#s","value":"b"])] {
            await #expect(throws: PolicyDenial.self) {
                _ = try await Task.detached { try host.call(tool, arguments: args, transport: .stdio, sessionID: "as_observer", readOnly: true) }.value
            }
        }
        #expect(browser.authorizations == 0 && browser.dialogResponses == 0 && browser.selectRequests.isEmpty)
        #expect(browser.nativeDialog == dialog)
    }

}

@Suite("Navigation cannot execute code through its URL")
struct AgentNavigationSchemeTests {
    @Test("new input tools validate bounded values and preserve replacement text")
    func newInputSchemasAreEnforced() {
        #expect(ToolCatalog.validate("fill", arguments: ["tab_id": "si_1", "handle": "eh_1", "text": ""]) ==
            .success(["tab_id": "si_1", "handle": "eh_1", "text": "", "diff": "summary"]))
        #expect(ToolCatalog.validate("fill", arguments: ["tab_id": "si_1", "handle": "eh_1", "text": "  café 🦀  "]) ==
            .success(["tab_id": "si_1", "handle": "eh_1", "text": "  café 🦀  ", "diff": "summary"]))
        for value in ["NaN", "inf", "5001", "-5001"] {
            guard case .failure = ToolCatalog.validate("scroll", arguments: ["tab_id": "si_1", "delta_y": value]) else {
                Issue.record("Unbounded scroll value accepted: \(value)"); continue
            }
        }
        // `scroll` shares `fill`'s validator and must NOT come out of it with a diff mode: a
        // viewport pan is not on the change-diff whitelist, and an argument the schema never
        // declared would be the drift the happy-path test exists to catch.
        #expect(ToolCatalog.validate("scroll", arguments: ["tab_id": "si_1", "delta_y": "10"]) ==
            .success(["tab_id": "si_1", "delta_x": "0.0", "delta_y": "10.0"]))
        guard case .failure = ToolCatalog.validate("press_key", arguments: ["tab_id": "si_1", "handle": "eh_1", "key": "Command+Q"]) else {
            Issue.record("Browser shortcuts are not page keys"); return
        }
        #expect(ToolCatalog.validate(
            "press_key",
            arguments: ["tab_id": "si_1", "handle": "eh_1", "key": "e", "modifiers": "option,cmd"]
        ) == .success([
            "tab_id": "si_1", "handle": "eh_1", "key": "e", "modifiers": "option,cmd", "diff": "summary",
        ]))
        #expect(ToolCatalog.validate(
            "press_key",
            arguments: ["tab_id": "si_1", "handle": "eh_1", "key": "Tab", "modifiers": "Shift"]
        ) == .success([
            "tab_id": "si_1", "handle": "eh_1", "key": "Tab", "modifiers": "shift", "diff": "summary",
        ]))
        guard case .failure = ToolCatalog.validate(
            "press_key",
            arguments: ["tab_id": "si_1", "handle": "eh_1", "key": "e", "modifiers": "hyper"]
        ) else {
            Issue.record("An unknown modifier must be refused"); return
        }
        guard case .failure = ToolCatalog.validate(
            "press_key",
            arguments: ["tab_id": "si_1", "handle": "eh_1", "key": "Command+Q", "modifiers": "cmd"]
        ) else {
            Issue.record("A multi-character key is not a page key"); return
        }

        #expect(ToolCatalog.validate("get_surfaces", arguments: ["tab_id": "si_1"]) ==
            .success(["tab_id": "si_1"]))
        #expect(ToolCatalog.validate(
            "cancel_surface", arguments: ["tab_id": "si_1", "surface_id": "ns_file_1"]
        ) == .success(["tab_id": "si_1", "surface_id": "ns_file_1"]))
        guard case .failure = ToolCatalog.validate(
            "cancel_surface", arguments: ["tab_id": "si_1", "surface_id": "dlg_1"]
        ) else {
            Issue.record("A dialog is answered with handle_dialog, not cancelled"); return
        }
        guard case .failure = ToolCatalog.validate(
            "cancel_surface", arguments: ["tab_id": "si_1"]
        ) else {
            Issue.record("cancel_surface requires a surface id"); return
        }
    }

    @Test("cooperation tools have explicit capabilities and work text is bounded")
    func cooperationContractsAreExplicit() {
        #expect(ToolCatalog.cooperation.map(\.name) == ["get_cooperation", "list_work", "submit_work"])
        #expect(ToolCatalog.pageActions.map(\.name) == ["cancel_surface", "handle_dialog", "select_option", "fill", "check", "set_field", "upload_file", "fill_secret", "press_key", "scroll", "scroll_into_view", "click_at"])
        #expect(PolicyEngine.capability(forTool: "get_cooperation") == .readSidebar)
        #expect(PolicyEngine.capability(forTool: "list_work") == .readSidebar)
        #expect(PolicyEngine.capability(forTool: "submit_work") == .askUser)
        #expect(PolicyEngine.capability(forTool: "fill_secret") == .useSecret)
        #expect(PolicyEngine.capability(forTool: "upload_file") == .uploadFile)
        for tool in ToolCatalog.pageActions where !["fill_secret", "upload_file"].contains(tool.name) {
            #expect(PolicyEngine.capability(forTool: tool.name) == .actPage)
        }
        guard case .failure = ToolCatalog.validate("submit_work", arguments: ["title": "Result", "summary": String(repeating: "x", count: 32_769)]) else {
            Issue.record("Oversized work must fail at the wire boundary"); return
        }
        guard case .failure = ToolCatalog.validate("submit_work", arguments: ["title": "Result", "summary": "Done", "tab_ids": "[\"pf_personal\"]"]) else {
            Issue.record("A work artifact must reference tabs, not an entire profile"); return
        }
    }

    @Test("both navigation entry points reject executable and external application schemes")
    func unsafeSchemesAreRefused() {
        for url in ["javascript:alert(1)", "JaVaScRiPt:void(0)", "chrome://settings", "mailto:person@example.test", "customapp:run"] {
            for tool in ["navigate", "open_tab"] {
                let arguments = ["tab_id": "si_example", "url": url]
                guard case .failure = ToolCatalog.validate(tool, arguments: arguments) else {
                    Issue.record("\(tool) accepted \(url)"); continue
                }
            }
        }
    }

    @Test("policy refuses script URLs even for an all-capabilities grant")
    func policyDefendsBypass() throws {
        let profile = EngineProfileID.mint()
        let grant = SessionGrant(capabilities: Set(SessionGrant.Capability.allCases), profileID: profile, transport: .stdio)
        let request = PolicyRequest(tool: "navigate", capability: .actTabsOwn,
            targetProfileID: profile, targetURL: try #require(URL(string: "javascript:void(0)")))
        guard case .deny = PolicyEngine().evaluate(request, grant: grant) else {
            Issue.record("A script URL must never be admitted as navigation"); return
        }
    }

    @Test("supported browser destinations stay available and file still requires its own capability")
    func ordinaryNavigationAndFileGate() throws {
        for url in ["https://example.test", "http://localhost:8080", "about:blank", "data:text/html,hello", "file:///tmp/example"] {
            guard case .success = ToolCatalog.validate("open_tab", arguments: ["url": url]) else {
                Issue.record("Supported URL was refused: \(url)"); continue
            }
        }
        let profile = EngineProfileID.mint()
        let request = PolicyRequest(tool: "open_tab", capability: .actTabsOwn,
            targetURL: try #require(URL(string: "file:///tmp/example")))
        guard case .deny(let missing, _) = PolicyEngine().evaluate(request, grant: .acting(profileID: profile, transport: .stdio)) else {
            Issue.record("The existing file boundary must remain enforced"); return
        }
        #expect(missing == .navigateFile)
    }

}
