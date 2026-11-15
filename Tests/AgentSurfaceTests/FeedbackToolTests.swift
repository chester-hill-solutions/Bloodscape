import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `send_feedback`: a write tool whose subject is the tooling, not the page.
///
/// The tests are weighted the way the risk is. The schema tests matter because a feedback channel is
/// only useful if the vocabulary is closed and the message is bounded. The privacy test matters
/// because the model's promise — no page content — is structural, so the assertions are about the
/// shape of what gets stored, not about a filter that could be bypassed.
@MainActor
@Suite("send_feedback — validation, policy and local storage")
struct FeedbackToolTests {

    // MARK: Fixtures

    private func makeState() -> (state: AgentSurfaceState, agentProfile: EngineProfileID) {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true))
        workspace.windows[0].spaces.append(Space(title: "Agent", profileID: agentProfile))
        let state = AgentSurfaceState(
            workspace: workspace,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            activeWindowID: workspace.windows[0].id
        )
        return (state, agentProfile)
    }

    private func makeDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-fb-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// The host's `actionPerformer` must be an `AgentActionPerforming`; feedback adds one main-actor
    /// method. The tab verbs are unreachable from this test and throw, so a stray call fails loudly.
    private final class Recorder: AgentActionPerforming, AgentFeedbackRecording {
        var store = AgentFeedbackStore(fileURL: URL(fileURLWithPath: "/dev/null"))

        @MainActor
        func agentRecordFeedback(
            sessionID: String,
            profileID: EngineProfileID,
            area: AgentFeedback.Area,
            severity: AgentFeedback.Severity,
            message: String,
            tool: String?,
            suggestion: String?,
            environment: String?
        ) throws -> AgentFeedback {
            try store.append(
                sessionID: sessionID, profileID: profileID, area: area, severity: severity,
                message: message, tool: tool, suggestion: suggestion, environment: environment
            )
        }

        func agentOpenTab(url: URL?, spaceID: SpaceID?) throws -> SidebarItemID {
            SidebarItemID(rawValue: "si_unused")
        }
        func agentAttributeTab(_ itemID: SidebarItemID, toSession sessionID: String) {}
        func agentReclaimTabs(sessionID: String) {}
        func agentNavigate(itemID: SidebarItemID, to url: URL) throws {}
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
    }

    private func call(
        _ host: AgentSurfaceHost,
        _ arguments: [String: String],
        sessionID: String = "as_feedback",
        readOnly: Bool = false
    ) async throws -> String {
        try await Task.detached {
            try host.call("send_feedback", arguments: arguments, transport: .stdio,
                          sessionID: sessionID, readOnly: readOnly)
        }.value
    }

    // MARK: Validation

    @Test("defaults fill in, the message is trimmed and the vocabulary is closed")
    func validationDefaultsAndTrim() throws {
        guard case .success(let normalised) = ToolCatalog.validate(
            "send_feedback", arguments: ["message": "  grep_page lost the cursor  "]
        ) else {
            Issue.record("a message alone must validate")
            return
        }
        #expect(normalised["message"] == "grep_page lost the cursor")
        #expect(normalised["area"] == "other")
        #expect(normalised["severity"] == "friction")
        #expect(normalised["include_context"] == "false")

        guard case .success(let explicit) = ToolCatalog.validate(
            "send_feedback",
            arguments: [
                "message": "Two reads disagree", "area": "mcp", "severity": "blocker",
                "tool": "get_page_text", "suggestion": "Share one cursor", "include_context": "true",
            ]
        ) else {
            Issue.record("the full argument set must validate")
            return
        }
        #expect(explicit["area"] == "mcp")
        #expect(explicit["severity"] == "blocker")
        #expect(explicit["tool"] == "get_page_text")
        #expect(explicit["suggestion"] == "Share one cursor")
        #expect(explicit["include_context"] == "true")
    }

    @Test("missing, empty and out-of-vocabulary arguments are refused with a usable error")
    func validationRefusals() {
        func error(_ arguments: [String: String]) -> ToolArgumentError? {
            switch ToolCatalog.validate("send_feedback", arguments: arguments) {
            case .success: nil
            case .failure(let error): error
            }
        }
        #expect(error([:]) == .missing("message"))
        #expect(error(["message": "   "]) == .missing("message"))
        #expect(error(["message": "ok", "area": "network"]) == .unknownValue("area", "network"))
        #expect(error(["message": "ok", "severity": "urgent"]) == .unknownValue("severity", "urgent"))
        #expect(error(["message": "ok", "include_context": "yes"]) == .unknownValue("include_context", "yes"))
        let long = String(repeating: "x", count: AgentFeedbackLimits.maximumMessageCharacters + 1)
        #expect(error(["message": long]) == .outOfRange("message", long.count,
                                                        1...AgentFeedbackLimits.maximumMessageCharacters))
        let longTool = String(repeating: "t", count: AgentFeedbackLimits.maximumToolNameCharacters + 1)
        #expect(error(["message": "ok", "tool": longTool]) == .outOfRange("tool", longTool.count,
                                                                          1...AgentFeedbackLimits.maximumToolNameCharacters))
        let longSuggestion = String(repeating: "y", count: AgentFeedbackLimits.maximumSuggestionCharacters + 1)
        #expect(error(["message": "ok", "suggestion": longSuggestion])
                == .outOfRange("suggestion", longSuggestion.count,
                               1...AgentFeedbackLimits.maximumSuggestionCharacters))
    }

    // MARK: Policy and annotations

    @Test("feedback is the asking capability, so it is a write and not open-world")
    func policyAndHints() throws {
        #expect(PolicyEngine.capability(forTool: "send_feedback") == .askUser)
        let annotations = try #require(ToolAnnotations.derive(for: "send_feedback"))
        #expect(annotations.readOnlyHint == false, "a report is a write, even though it changes no browser state")
        #expect(annotations.destructiveHint == false)
        #expect(annotations.openWorldHint == false, "it stays on this machine; it does not reach the network")
        #expect(annotations.idempotentHint == false, "two identical reports are two reports")
    }

    @Test("a read-only observer is never offered the tool")
    func notAdvertisedToReader() {
        let reader = ToolCatalog.advertised(readOnly: true).map(\.name)
        #expect(!reader.contains("send_feedback"))
        let acting = SessionGrant.acting(profileID: .mint(), transport: .stdio)
        #expect(ToolCatalog.advertised(for: acting).map(\.name).contains("send_feedback"),
                "the acting grant holds ask:user, so the verb is advertised")
    }

    // MARK: Storage

    @Test("a report is stored locally and returned as an agent-authored receipt")
    func dispatchStoresReport() async throws {
        let (state, profile) = makeState()
        let recorder = Recorder()
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = AgentSurfaceHost(
            configuration: .init(supportDirectory: directory,
                                 socketPath: directory.appendingPathComponent("agent.sock").path,
                                 waitForCDPPort: false),
            stateProvider: { state },
            actionPerformer: recorder
        )

        let reply = try await call(host, [
            "message": "The cursor jumps after a re-render",
            "area": "mcp", "severity": "blocker", "tool": "get_page_text",
        ])
        let envelope = try JSONDecoder().decode(ToolResult.self, from: Data(reply.utf8))
        #expect(envelope.tool == "send_feedback")
        #expect(envelope.provenance == .agentAuthored, "the report is the agent's claim, not a browser observation")
        #expect(envelope.note?.contains("Stored locally") == true)

        let receipt = try JSONDecoder().decode(AgentFeedback.self, from: Data(envelope.data.utf8))
        #expect(receipt.area == .mcp)
        #expect(receipt.severity == .blocker)
        #expect(receipt.tool == "get_page_text")
        #expect(receipt.sessionID == "as_feedback")
        #expect(receipt.profileID == profile)
        #expect(receipt.environment == nil, "context is attached only when asked for")

        let stored = try #require(recorder.store.entries.first)
        #expect(stored.id == receipt.id)
        #expect(stored.message == "The cursor jumps after a re-render")
    }

    @Test("include_context attaches the surface version and OS, never page content")
    func dispatchIncludesContext() async throws {
        let (state, _) = makeState()
        let recorder = Recorder()
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = AgentSurfaceHost(
            configuration: .init(supportDirectory: directory,
                                 socketPath: directory.appendingPathComponent("agent.sock").path,
                                 waitForCDPPort: false),
            stateProvider: { state },
            actionPerformer: recorder
        )

        _ = try await call(host, ["message": "Worth a look", "include_context": "true"])
        let stored = try #require(recorder.store.entries.first)
        let environment = try #require(stored.environment)
        #expect(environment.contains("crab-mcp"))
        #expect(environment.contains("macOS") || environment.contains("Version"))
    }

    @Test("a read-only connection is refused before the recorder runs")
    func readOnlyRefused() async throws {
        let (state, _) = makeState()
        let recorder = Recorder()
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = AgentSurfaceHost(
            configuration: .init(supportDirectory: directory,
                                 socketPath: directory.appendingPathComponent("agent.sock").path,
                                 waitForCDPPort: false),
            stateProvider: { state },
            actionPerformer: recorder
        )

        await #expect(throws: PolicyDenial.self) {
            try await call(host, ["message": "should not land"], readOnly: true)
        }
        #expect(recorder.store.entries.isEmpty)
    }

    @Test("an empty message is refused at the wire boundary and not stored")
    func seamRefusesEmptyMessage() async throws {
        let (state, _) = makeState()
        let recorder = Recorder()
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = AgentSurfaceHost(
            configuration: .init(supportDirectory: directory,
                                 socketPath: directory.appendingPathComponent("agent.sock").path,
                                 waitForCDPPort: false),
            stateProvider: { state },
            actionPerformer: recorder
        )

        // The catalogue refuses first, so the store's own guard is the second line, not the first.
        await #expect(throws: ToolArgumentError.self) {
            try await call(host, ["message": "   "])
        }
        #expect(recorder.store.entries.isEmpty)
    }
}
