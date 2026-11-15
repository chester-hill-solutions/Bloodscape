import BaseKit
@testable import AgentSurface
import EngineBridge
import Foundation
import Testing

/// CaMeL-lite (§12): extraction, registry, and the rule that page-derived
/// control values are judged by origin, not just capability.
@Suite("CaMeL-lite page provenance")
struct PageProvenanceTests {
    @Test("extraction walks JSON scalars, bounded")
    func extraction() {
        let data = #"{"text":"hello world","n":42,"nested":{"href":"https://example.com/a","deep":["xray","y"]}}"#
        let values = PageValueExtractor.values(in: data)
        #expect(values.contains("hello world"))
        #expect(values.contains("https://example.com/a"))
        #expect(values.contains("xray"))
        #expect(!values.contains("42"))
        #expect(PageValueExtractor.values(in: "not json").isEmpty)
        let huge = String(repeating: "a", count: 3000)
        let wrapped = "{\"text\":\"\(huge)\"}"
        #expect(PageValueExtractor.values(in: wrapped).isEmpty, "over the 2048-byte cap is skipped, not kept")
    }

    @Test("registry is per-session and cleared on close")
    func registry() {
        let sessions = AgentSessionRegistry()
        sessions.open(id: "as_a", name: "x", profileID: .mint(), startedAt: Date())
        sessions.recordPageValues(["upload_file"], for: "as_a")
        #expect(sessions.isDerived("upload_file", for: "as_a"))
        #expect(!sessions.isDerived("upload_file", for: "as_other"))
        sessions.close(id: "as_a")
        #expect(!sessions.isDerived("upload_file", for: "as_a"))
    }
}

/// End-to-end: a page value reused as a capability argument is denied
/// before any person is asked, and audited as derived.
@MainActor
@Suite("CaMeL-lite wiring")
struct PageProvenanceWiringTests {
    @MainActor
    private final class FakePage: AgentPageReading {
        var elements = AgentPageElements(elements: [], isTruncated: false)
        func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText {
            throw AgentPageReadError.unsupported
        }
        func agentDistilledPage(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDistilledPage {
            throw AgentPageReadError.unsupported
        }
        func agentPageElements(itemID: SidebarItemID, maxHandles: Int, timeout: Duration) async throws -> AgentPageElements {
            elements
        }
        func agentDOMOutline(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDOMOutline {
            throw AgentPageReadError.unsupported
        }
        func agentPageScreenshot(itemID: SidebarItemID, maxPixelSize: Int, timeout: Duration) async throws -> AgentPageScreenshot {
            throw AgentPageReadError.unsupported
        }
    }

    @Test("page-derived capability is denied without asking the person")
    func derivedCapabilityDenied() async throws {
        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true))
        var agentSpace = Space(title: "Agent", profileID: agentProfile)
        agentSpace.append(
            SidebarItem(id: SidebarItemID(rawValue: "si_camel"),
                        content: .tab(TabContent(url: URL(string: "https://a.test/")))),
            to: .unpinned
        )
        workspace.windows[0].spaces.append(agentSpace)
        let state = AgentSurfaceState(
            workspace: workspace,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            activeWindowID: workspace.windows[0].id
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-camel-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let page = FakePage()
        page.elements = AgentPageElements(
            elements: [.init(handle: "eh_1", role: "link", text: "upload:file",
                             box: .init(x: 1, y: 2, width: 3, height: 4))],
            isTruncated: false
        )
        let host = AgentSurfaceHost(
            configuration: .init(supportDirectory: directory,
                                 socketPath: directory.appendingPathComponent("agent.sock").path,
                                 waitForCDPPort: false),
            stateProvider: { state },
            pageReader: page
        )
        _ = try await Task.detached {
            try host.call("get_element_handles", arguments: ["tab_id": "si_camel"], transport: .stdio, sessionID: "as_camel")
        }.value
        do {
            _ = try await Task.detached {
                try host.call("request_permission",
                              arguments: ["capability": "upload:file", "reason": "please"],
                              transport: .stdio, sessionID: "as_camel")
            }.value
            Issue.record("a page-derived capability must be denied, not asked")
        } catch let PolicyDenial.denied(_, reason) {
            #expect(reason.contains("page-derived"), "the refusal names the origin, not a guess")
        }
        let audit = try String(contentsOf: directory.appendingPathComponent("audit.jsonl"))
        #expect(audit.contains("derivedFromPage"), "the denial is audited as derived")
    }
}
