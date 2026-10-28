import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@MainActor
@Suite("Reliability remediation at startup and authority boundaries")
struct ReliabilityRemediationTests {
    private struct Harness {
        let controller: BrowserController
        let first: SidebarItemID
        let second: SidebarItemID
        let firstTab: FakeEngineTab
        let secondTab: FakeEngineTab
    }

    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("crab-reliability-" + UUID().uuidString)
    }

    private func make(store: WorkspaceStore, root: URL, restoringTabs: Bool = true,
                      savedSettings: Bool = false) -> BrowserController {
        let settingsURL = root.appendingPathComponent("settings.json")
        let settings = savedSettings ? SettingsStore.load(from: settingsURL)
            : SettingsStore(fileURL: settingsURL, settings: BrowserSettings(restoreSessionOnLaunch: restoringTabs))
        return BrowserController.make(engine: FakeEngine(), store: store,
            history: HistoryStore(fileURL: root.appendingPathComponent("history.json")),
            downloads: DownloadStore(fileURL: root.appendingPathComponent("downloads.json")), settings: settings)
    }

    private func harness(root: URL) throws -> Harness {
        let firstProfile = Profile(name: "Personal A"), secondProfile = Profile(name: "Personal B")
        let agentProfile = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        let first = SidebarItem(content: .tab(.init(url: URL(string: "https://same.example/a"))))
        let second = SidebarItem(content: .tab(.init(url: URL(string: "https://same.example/b"))))
        let personal = Space(title: "A", profileID: firstProfile.id, unpinned: [first], content: [.init(itemID: first.id)])
        let other = Space(title: "B", profileID: secondProfile.id, unpinned: [second], content: [.init(itemID: second.id)])
        let agent = Space(title: "Agent", profileID: agentProfile.id)
        let window = Window(spaces: [personal, other, agent], activeSpaceID: personal.id)
        let controller = BrowserController(engine: FakeEngine(),
            workspace: .init(profiles: [firstProfile, secondProfile, agentProfile], windows: [window]),
            windowID: window.id,
            settings: SettingsStore(fileURL: root.appendingPathComponent("settings.json")))
        controller.agentDidOpenSession(.init(id: "session", name: "Agent", profileID: agentProfile.id))
        return Harness(controller: controller, first: first.id, second: second.id,
            firstTab: try #require(controller.ensureTab(for: first.id) as? FakeEngineTab),
            secondTab: try #require(controller.ensureTab(for: second.id) as? FakeEngineTab))
    }

    private var camera: EnginePermissionRequest {
        .init(permission: .camera, requestingOrigin: URL(string: "https://same.example"))
    }

    @Test("person control ends programmatic input only in the affected tab")
    func personControlEndsInput() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), c = h.controller
        let actions: [() -> Void] = [
            { c.takeOverTab(h.first) },
            { c.stopSharingTab(h.first) },
            { c.keepAgentTab(h.first) },
            { c.personInteracted(with: h.first) },
            { c.shareTab(h.first, with: "session", goal: "Continue from a fresh read") }
        ]
        for action in actions {
            let previous = h.firstTab.endedProgrammaticInputCount
            action()
            #expect(h.firstTab.endedProgrammaticInputCount > previous)
            #expect(h.secondTab.endedProgrammaticInputCount == 0)
        }
    }

    @Test("pause and disconnect clear input state in every live tab")
    func globalControlEndsInput() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root)
        h.controller.pauseAgents()
        #expect(h.firstTab.endedProgrammaticInputCount == 1)
        #expect(h.secondTab.endedProgrammaticInputCount == 1)
        _ = h.controller.disconnectAgentClients()
        #expect(h.firstTab.endedProgrammaticInputCount == 2)
        #expect(h.secondTab.endedProgrammaticInputCount == 2)
    }

    @Test("session end clears shared and attributed input without touching another tab")
    func sessionEndClearsOwnedInput() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), c = h.controller
        let owned = try c.agentOpenTab(url: URL(string: "https://same.example/agent"), spaceID: nil)
        c.agentAttributeTab(owned, toSession: "session")
        let ownedTab = try #require(c.tab(for: owned) as? FakeEngineTab)
        c.shareTab(h.first, with: "session", goal: "Prepare this page")
        let before = h.firstTab.endedProgrammaticInputCount
        c.agentCooperationSessionEnded(sessionID: "session")
        #expect(h.firstTab.endedProgrammaticInputCount == before + 1)
        #expect(ownedTab.endedProgrammaticInputCount == 1)
        #expect(h.secondTab.endedProgrammaticInputCount == 0)
    }

    @Test("controller startup with tab restore disabled keeps approved work on disk")
    func restoreOffKeepsReviewedWork() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(url: root.appendingPathComponent("workspace.json"))
        var saved = Workspace.bootstrap(defaultProfileID: .mint())
        let item = try saved.submitWork(sessionID: "author", title: "Kept answer", summary: "Durable sentinel")
        let reviewed = try saved.reviewWork(id: item.id, decision: .approve, comment: "Keep this review")
        try store.save(saved)
        let controller = make(store: store, root: root, restoringTabs: false)
        #expect(controller.workspace.workItems == [reviewed])
        #expect(try store.load().workItems == [reviewed])
    }

    private func verifyRecoveryPreservesOriginal(_ original: Data) throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = WorkspaceStore(url: root.appendingPathComponent("workspace.json"))
        try original.write(to: store.url)
        let controller = make(store: store, root: root)
        let recoveryURL = try #require(controller.workspaceRecoveryURL)
        let nextURL = URL(string: "https://recovery.example/new-work")!
        controller.openTab(url: nextURL)
        #expect(try Data(contentsOf: store.url) == original)
        #expect(try WorkspaceStore(url: recoveryURL).load().allItems.contains { $0.url == nextURL })
        let restarted = make(store: store, root: root)
        #expect(restarted.workspaceRecoveryURL == recoveryURL)
        #expect(restarted.workspace.allItems.contains { $0.url == nextURL })
        #expect(try Data(contentsOf: store.url) == original)
    }

    @Test("a newer workspace survives startup and later autosaves without being overwritten")
    func futureSchemaIsPreservedThroughRecovery() throws {
        try verifyRecoveryPreservesOriginal(Data(#"{"schemaVersion":999,"document":{"future":"sentinel"}}"#.utf8))
    }

    @Test("corrupt original bytes survive recovery mutations and another launch")
    func corruptOriginalIsPreservedThroughRecovery() throws {
        try verifyRecoveryPreservesOriginal(Data("original incomplete workspace {".utf8))
    }

    @Test("allowing one personal profile never grants another profile on the same origin")
    func personalPermissionIsProfileScoped() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), controller = h.controller
        #expect(controller.engineTab(h.firstTab, decidePermission: camera) == .prompt)
        controller.decideSitePermission(try #require(controller.pendingSitePermissions.first), allowed: true)
        #expect(controller.engineTab(h.firstTab, decidePermission: camera) == .grant)
        #expect(controller.engineTab(h.secondTab, decidePermission: camera) == .prompt)
        controller.decideSitePermission(try #require(controller.pendingSitePermissions.first), allowed: false)
        #expect(controller.engineTab(h.secondTab, decidePermission: camera) == .deny)
        #expect(controller.engineTab(h.firstTab, decidePermission: camera) == .grant)
    }

    @Test("saved permissions survive reminted engine IDs while staying scoped to their profile")
    func permissionsSurviveEngineIdentityRemapping() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root)
        let store = WorkspaceStore(url: root.appendingPathComponent("workspace.json"))
        try store.save(h.controller.workspace)
        let first = make(store: store, root: root)
        let firstTab = try #require(first.ensureTab(for: h.first))
        #expect(first.engineTab(firstTab, decidePermission: camera) == .prompt)
        first.decideSitePermission(try #require(first.pendingSitePermissions.first), allowed: true)
        let oldProfileID = firstTab.profileID
        let storageID = try #require(first.workspace.profile(oldProfileID)?.storageID)

        let restarted = make(store: store, root: root, savedSettings: true)
        let sameTab = try #require(restarted.ensureTab(for: h.first))
        let otherTab = try #require(restarted.ensureTab(for: h.second))
        #expect(sameTab.profileID != oldProfileID)
        #expect(restarted.workspace.profile(sameTab.profileID)?.storageID == storageID)
        #expect(restarted.engineTab(sameTab, decidePermission: camera) == .grant)
        #expect(restarted.engineTab(otherTab, decidePermission: camera) == .prompt)
    }

    @Test("old broad personal permission keys do not silently authorize either personal profile")
    func legacyBroadPermissionsDoNotGrant() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root)
        h.controller.settings.sitePermissions["personal|https://same.example:443|camera"] = true
        #expect(h.controller.engineTab(h.firstTab, decidePermission: camera) == .prompt)
        #expect(h.controller.engineTab(h.secondTab, decidePermission: camera) == .prompt)
        #expect(h.controller.pendingSitePermissions.count == 2)
    }

    @Test("taking over an unshared agent tab keeps it and blocks implicit authority on disconnect")
    func takeoverOfAgentTabCannotBeUndoneByDefaultProfileAccess() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), controller = h.controller
        let id = try controller.agentOpenTab(url: URL(string: "https://same.example/agent"), spaceID: nil)
        controller.agentAttributeTab(id, toSession: "session")
        let tab = try #require(controller.tab(for: id))
        controller.takeOverTab(id)
        #expect(throws: CooperationError.takenOver) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session", tool: "navigate", itemID: id)
        }
        controller.agentReclaimTabs(sessionID: "session")
        #expect(controller.tab(for: id) === tab)
        #expect(controller.item(id) != nil)
    }

    @Test("a person's click claims only that tab instead of pausing every agent")
    func personInteractionClaimsOnlyTheTab() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), controller = h.controller
        let id = try controller.agentOpenTab(url: URL(string: "https://same.example/agent"), spaceID: nil)
        controller.agentAttributeTab(id, toSession: "session")

        controller.personInteracted(with: id)

        #expect(controller.agentHeldTabs.contains(id))
        #expect(!controller.cooperation.isPaused)
        // The tab is claimed, so the agent is refused here...
        #expect(throws: CooperationError.takenOver) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session", tool: "navigate", itemID: id)
        }
    }

    @Test("the person can hand a taken-over agent tab back; the agent still cannot take it")
    func personCanHandAgentTabBack() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), controller = h.controller
        let id = try controller.agentOpenTab(url: URL(string: "https://same.example/agent"), spaceID: nil)
        controller.agentAttributeTab(id, toSession: "session")

        controller.takeOverTab(id)
        #expect(controller.agentHeldTabs.contains(id))
        // The property this must not weaken: an agent asking again is still refused.
        #expect(throws: CooperationError.takenOver) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session", tool: "navigate", itemID: id)
        }
        controller.agentReclaimTabs(sessionID: "session")
        #expect(throws: CooperationError.takenOver) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session", tool: "navigate", itemID: id)
        }

        // Only the person's explicit hand-back clears it.
        controller.handAgentTabBack(id)
        #expect(!controller.agentHeldTabs.contains(id))
        _ = try controller.agentAuthorizeOperation(sessionID: "session", tool: "navigate", itemID: id)
    }

    @Test("stopping an agent tab share keeps person control after the explicit grant is removed")
    func stopSharingCannotRestoreImplicitAgentControl() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), controller = h.controller
        let id = try controller.agentOpenTab(url: URL(string: "https://same.example/agent"), spaceID: nil)
        controller.agentAttributeTab(id, toSession: "session")
        controller.shareTab(id, with: "session", goal: "Prepare this page")
        controller.stopSharingTab(id)
        #expect(controller.cooperation.sharedTabs[id] == nil)
        for tool in ["navigate", "get_page_text"] {
            #expect(throws: CooperationError.takenOver) {
                _ = try controller.agentAuthorizeOperation(sessionID: "session", tool: tool, itemID: id)
            }
        }
        controller.agentReclaimTabs(sessionID: "session")
        #expect(controller.item(id) != nil)
        #expect(controller.tab(for: id) != nil)
    }

    @Test("an explicit new share permits edits only after reading the person's corrected page")
    func explicitReshareStillRequiresFreshRead() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), controller = h.controller
        let id = try controller.agentOpenTab(url: URL(string: "https://same.example/agent"), spaceID: nil)
        let tab = try #require(controller.tab(for: id) as? FakeEngineTab)
        controller.takeOverTab(id)
        controller.stopSharingTab(id)
        controller.shareTab(id, with: "session", goal: "Continue from my correction")
        #expect(throws: CooperationError.freshReadRequired) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session", tool: "navigate", itemID: id)
        }
        tab.pageText = "Corrected by the person 🦀"
        let readContext = try controller.agentAuthorizeOperation(sessionID: "session", tool: "get_page_text", itemID: id)
        let page = try await AgentOperationContext.$current.withValue(readContext) {
            try await controller.agentPageText(itemID: id, maxBytes: 1_024, timeout: .seconds(1))
        }
        #expect(page.text == "Corrected by the person 🦀")
        let writeContext = try controller.agentAuthorizeOperation(sessionID: "session", tool: "navigate", itemID: id)
        let destination = URL(string: "https://same.example/continued")!
        try AgentOperationContext.$current.withValue(writeContext) { try controller.agentNavigate(itemID: id, to: destination) }
        #expect(tab.calls.contains(.load(destination)))
    }

    @Test("explicit resharing transfers attributed work and the old session cannot reclaim it")
    func explicitReshareTransfersAttribution() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), controller = h.controller
        let profile = try #require(controller.workspace.agentProfileID)
        controller.agentDidOpenSession(.init(id: "replacement", name: "Replacement", profileID: profile))
        let id = try controller.agentOpenTab(url: URL(string: "https://same.example/agent"), spaceID: nil)
        controller.agentAttributeTab(id, toSession: "session")
        let tab = try #require(controller.tab(for: id) as? FakeEngineTab)
        controller.takeOverTab(id)
        controller.stopSharingTab(id)
        controller.shareTab(id, with: "replacement", goal: "Continue with a different agent")
        controller.agentReclaimTabs(sessionID: "session")
        #expect(controller.tab(for: id) === tab)
        tab.pageText = "Person's corrected page"
        let context = try controller.agentAuthorizeOperation(sessionID: "replacement", tool: "get_page_text", itemID: id)
        let page = try await AgentOperationContext.$current.withValue(context) {
            try await controller.agentPageText(itemID: id, maxBytes: 1_024, timeout: .seconds(1))
        }
        #expect(page.text == "Person's corrected page")
        #expect(throws: CooperationError.foreignSession) {
            _ = try controller.agentAuthorizeOperation(sessionID: "session", tool: "get_page_text", itemID: id)
        }
    }

    @Test("native page interaction supersedes a delayed page preview without opening its composer")
    func pageInputCancelsDelayedPreview() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), controller = h.controller
        var pending: CheckedContinuation<EnginePageText?, Never>?
        h.firstTab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let request = Task { await controller.askAboutCurrentPage() }
        while pending == nil { await Task.yield() }
        let focus = controller.personTurns.composerFocusRequest
        controller.personInteracted(with: h.first)
        pending?.resume(returning: .init(text: "Late excerpt", isTruncated: false))
        await request.value
        #expect(controller.personTurns.composerFocusRequest == focus)
        #expect(!controller.personTurns.isPresented)
    }

    @Test("typing in an unchanged local field supersedes a delayed page preview without taking over the page")
    func localFieldTypingCancelsDelayedPreview() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), controller = h.controller
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let content = try #require(window.contentView)
        let field = NSTextField(string: "Conversation search")
        field.frame = NSRect(x: 10, y: 10, width: 250, height: 24)
        content.addSubview(h.firstTab.view)
        content.addSubview(field)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        controller.shareTab(h.first, with: "session", goal: "Observe this page")
        var pending: CheckedContinuation<EnginePageText?, Never>?
        h.firstTab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let request = Task { await controller.askAboutCurrentPage() }
        while pending == nil { await Task.yield() }
        let focus = controller.personTurns.composerFocusRequest
        controller.personTyped(in: window)
        editor.string += "x"
        pending?.resume(returning: .init(text: "Late excerpt", isTruncated: false))
        await request.value
        #expect(window.firstResponder === editor)
        #expect(controller.personTurns.composerFocusRequest == focus)
        #expect(!controller.personTurns.isPresented)
        #expect(controller.cooperation.sharedTabs[h.first]?.control == .agent)
    }

    @Test("the final selector probe returns no protected evidence after takeover or grant revocation")
    func finalSelectorProbeRevalidatesAuthority() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        for revoke in [false, true] {
            let h = try harness(root: root), controller = h.controller
            controller.shareTab(h.first, with: "session", goal: "Observe this page")
            let context = try controller.agentAuthorizeOperation(sessionID: "session", tool: "wait_for_selector", itemID: h.first)
            h.firstTab.selectorMatches = [.init(matched: true, found: true, handle: "eh_protected", role: "textbox",
                                                box: .init(x: 1, y: 2, width: 30, height: 10))]
            let itemID = h.first
            h.firstTab.beforeSelectorResponse = { [weak controller] in
                if revoke { controller?.stopSharingTab(itemID) }
                else { controller?.takeOverTab(itemID) }
            }
            // Zero budget goes directly to the final probe, avoiding timing-dependent sleeps.
            await #expect(throws: CooperationError.staleAuthority) {
                try await AgentOperationContext.$current.withValue(context) {
                    try await controller.agentWaitForSelector(itemID: h.first, selector: "#protected", timeout: .zero)
                }
            }
            #expect(h.firstTab.requestedSelectors == ["#protected"])
        }
    }

    @Test("takeover during renderer activation cannot become a delayed click")
    func activationWaitRevalidatesAuthority() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let h = try harness(root: root), c = h.controller
        let id = try c.agentOpenTab(url: URL(string: "https://same.example/agent"), spaceID: nil)
        c.agentAttributeTab(id, toSession: "session")
        let tab = try #require(c.tab(for: id) as? FakeEngineTab)
        var pending: CheckedContinuation<Bool, Never>?
        tab.programmaticInputReadiness = { await withCheckedContinuation { pending = $0 } }
        let context = try c.agentAuthorizeOperation(sessionID: "session", tool: "click", itemID: id)
        let request = Task {
            try await AgentOperationContext.$current.withValue(context) {
                try await c.agentClick(itemID: id, handle: "eh_target", clickCount: 1)
            }
        }
        while pending == nil { await Task.yield() }
        c.takeOverTab(id)
        pending?.resume(returning: true)
        await #expect(throws: CooperationError.takenOver) { try await request.value }
        #expect(tab.requestedElementBoxHandles.isEmpty)
        #expect(!tab.calls.contains { if case .sendClick = $0 { true } else { false } })
    }

    @Test("activation failure, navigation and cancellation all stop input before geometry or delivery")
    func activationFailuresCannotDeliverInput() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        for scenario in ["failure", "navigation", "cancellation"] {
            let h = try harness(root: root), c = h.controller
            let id = try c.agentOpenTab(url: URL(string: "https://same.example/agent"), spaceID: nil)
            let tab = try #require(c.tab(for: id) as? FakeEngineTab)
            var pending: CheckedContinuation<Bool, Never>?
            tab.programmaticInputReadiness = { await withCheckedContinuation { pending = $0 } }
            let request = Task { try await c.agentClick(itemID: id, handle: "eh_target", clickCount: 1) }
            while pending == nil { await Task.yield() }
            if scenario == "navigation" { tab.documentVersion &+= 1 }
            if scenario == "cancellation" { request.cancel() }
            pending?.resume(returning: scenario != "failure")
            if scenario == "failure" {
                await #expect(throws: AgentPageActionError.timedOut(id)) { try await request.value }
            } else if scenario == "navigation" {
                await #expect(throws: CooperationError.staleAuthority) { try await request.value }
            } else {
                await #expect(throws: CancellationError.self) { try await request.value }
            }
            #expect(tab.requestedElementBoxHandles.isEmpty)
            #expect(!tab.calls.contains { if case .sendClick = $0 { true } else { false } })
        }
    }
}
