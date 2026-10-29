import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// The H4 audit: a person's share/remove/invalidate is recorded with the action and ids, never the
/// page text.
@MainActor
@Suite("Page-context audit")
struct PageContextAuditTests {

    @Test("a person share is audited by id and action, never text")
    func shareAudit() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("page-audit-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        workspace.profiles.append(Profile(name: "Agent", isIncognito: true, isAgentProfile: true))
        let state = AgentSurfaceState(
            workspace: workspace,
            history: HistoryStore(fileURL: directory.appendingPathComponent("history.json")),
            downloads: DownloadStore(fileURL: directory.appendingPathComponent("downloads.json")),
            activeWindowID: workspace.windows[0].id
        )
        let host = AgentSurfaceHost(
            configuration: .init(
                supportDirectory: directory,
                socketPath: directory.appendingPathComponent("agent.sock").path,
                waitForCDPPort: false,
                agentHTTPEnabled: false,
                agentHTTPToken: nil
            ),
            stateProvider: { state }
        )

        let page = PageSessionID.mint()
        let tab = SidebarItemID.mint()
        host.recordPageContextEvent(
            pageSessionID: page, sourceTabID: tab, action: .share, allowed: true
        )
        host.recordPageContextEvent(
            pageSessionID: page, sourceTabID: tab, action: .remove, allowed: true
        )
        host.recordPageContextEvent(
            pageSessionID: page, sourceTabID: tab, action: .share, allowed: false
        )

        let log = AuditLog.load(from: directory.appendingPathComponent("audit.jsonl"))
        #expect(log.entries.count == 3)
        let share = try #require(log.entries.first {
            $0.tool == "share_page_context" && $0.outcome == .allowed
        })
        #expect(share.initiator == .person)
        #expect(share.transport == .person)
        #expect(share.targetIDs == [page.rawValue, tab.rawValue])
        #expect(share.outcome == .allowed)
        #expect(log.entries.contains { $0.tool == "remove_page_context" })
        #expect(log.entries.contains { $0.tool == "share_page_context" && $0.outcome == .denied })

        let raw = try String(contentsOf: log.fileURL, encoding: .utf8)
        #expect(!raw.contains("page text"), "the audit never stores the page-authored text")
    }
}
