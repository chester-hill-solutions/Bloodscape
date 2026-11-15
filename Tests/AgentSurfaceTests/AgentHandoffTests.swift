import BaseKit
import EngineBridge
import Foundation
import Testing

#if canImport(Darwin)
import Darwin
#endif

@testable import AgentSurface

private final class HandoffLineInbox: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let predicate: @Sendable (String) -> Bool
        let continuation: CheckedContinuation<String?, Never>
    }
    private let lock = NSLock()
    private var lines: [String] = []
    private var waiters: [Waiter] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        var ready: [CheckedContinuation<String?, Never>] = []
        waiters.removeAll { waiter in
            guard waiter.predicate(line) else { return false }
            ready.append(waiter.continuation)
            return true
        }
        lock.unlock()
        ready.forEach { $0.resume(returning: line) }
    }

    func snapshot() -> [String] { lock.lock(); defer { lock.unlock() }; return lines }

    static func isNotification(_ line: String, method: String) -> Bool {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return object["method"] as? String == method
    }

    func waitForLine(timeout: TimeInterval = 5,
                     _ predicate: @escaping @Sendable (String) -> Bool) async -> String? {
        await withCheckedContinuation { continuation in
            let id = UUID()
            lock.lock()
            if let found = lines.first(where: predicate) {
                lock.unlock()
                continuation.resume(returning: found)
            } else {
                waiters.append(Waiter(id: id, predicate: predicate, continuation: continuation))
                lock.unlock()
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let index = self.waiters.firstIndex { $0.id == id }
                    let expired = index.map { self.waiters.remove(at: $0).continuation }
                    self.lock.unlock()
                    expired?.resume(returning: nil)
                }
            }
        }
    }
}

private final class HandoffNoticeInbox: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let predicate: @Sendable (AgentInboxNotice) -> Bool
        let continuation: CheckedContinuation<AgentInboxNotice?, Never>
    }
    private let lock = NSLock()
    private var notices: [AgentInboxNotice] = []
    private var waiters: [Waiter] = []
    func append(_ notice: AgentInboxNotice) {
        lock.lock()
        notices.append(notice)
        var ready: [CheckedContinuation<AgentInboxNotice?, Never>] = []
        waiters.removeAll { waiter in
            guard waiter.predicate(notice) else { return false }
            ready.append(waiter.continuation)
            return true
        }
        lock.unlock()
        ready.forEach { $0.resume(returning: notice) }
    }
    func snapshot() -> [AgentInboxNotice] { lock.lock(); defer { lock.unlock() }; return notices }

    func waitForNotice(timeout: TimeInterval = 5,
                       _ predicate: @escaping @Sendable (AgentInboxNotice) -> Bool) async -> AgentInboxNotice? {
        await withCheckedContinuation { continuation in
            let id = UUID()
            lock.lock()
            if let found = notices.first(where: predicate) {
                lock.unlock()
                continuation.resume(returning: found)
            } else {
                waiters.append(Waiter(id: id, predicate: predicate, continuation: continuation))
                lock.unlock()
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let index = self.waiters.firstIndex { $0.id == id }
                    let expired = index.map { self.waiters.remove(at: $0).continuation }
                    self.lock.unlock()
                    expired?.resume(returning: nil)
                }
            }
        }
    }
}

@MainActor
@Suite("Local handoff notice routing", .serialized, .timeLimit(.minutes(1)))
struct AgentHandoffTests {
    private struct Fixture {
        let host: AgentSurfaceHost
        let activity: AgentConversationTests.FakeActivityReporter
        let notices: HandoffNoticeInbox
        let directory: URL
    }

    private func makeFixture() throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("handoff-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let activity = AgentConversationTests.FakeActivityReporter()
        let notices = HandoffNoticeInbox()
        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        workspace.profiles.append(Profile(name: "Agent", isIncognito: true, isAgentProfile: true))
        let state = AgentSurfaceState(workspace: workspace,
            history: HistoryStore(fileURL: directory.appendingPathComponent("history.json")),
            downloads: DownloadStore(fileURL: directory.appendingPathComponent("downloads.json")),
            activeWindowID: workspace.windows[0].id)
        let host = AgentSurfaceHost(configuration: .init(supportDirectory: directory,
            socketPath: directory.appendingPathComponent("agent.sock").path,
            waitForCDPPort: false), stateProvider: { state },
            inboxNoticeSink: { notices.append($0) })
        host.activityReporter = activity
        host.start()
        return Fixture(host: host, activity: activity, notices: notices, directory: directory)
    }

    private func connect(_ fixture: Fixture, label: String) throws -> (UnixSocketChannel, HandoffLineInbox) {
        let inbox = HandoffLineInbox()
        let client = try UnixSocketListener.connect(
            path: fixture.directory.appendingPathComponent("agent.sock").path,
            queue: DispatchQueue(label: "handoff-\(label)-client"))
        client.onLine = { @Sendable line in inbox.append(line) }
        let data = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["clientInfo": ["name": label, "version": "1"]],
        ], options: [.sortedKeys])
        client.send(String(decoding: data, as: UTF8.self))
        return (client, inbox)
    }

    @Test("handoffs route to the exact live recipient and unknown or ended IDs are not broadcast")
    func recipientRoutingAndLifecycleNotice() async throws {
        let fixture = try makeFixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let (first, firstInbox) = try connect(fixture, label: "first")
        let (second, secondInbox) = try connect(fixture, label: "second")
        defer { first.close(); second.close() }
        let firstReplyLine = try #require(await firstInbox.waitForLine { (try? MCPResponse.decode($0).id) == .int(1) },
            "Timed out waiting for first initialize response. Lines: \(firstInbox.snapshot())")
        let secondReplyLine = try #require(await secondInbox.waitForLine { (try? MCPResponse.decode($0).id) == .int(1) },
            "Timed out waiting for second initialize response. Lines: \(secondInbox.snapshot())")
        #expect(try MCPResponse.decode(firstReplyLine).id == .int(1))
        #expect(try MCPResponse.decode(secondReplyLine).id == .int(1))
        let sessions = fixture.activity.opened
        #expect(sessions.count == 2)

        let firstSession = try #require(sessions.first { $0.name == "first" })
        let secondSession = try #require(sessions.first { $0.name == "second" })
        let handoff = AgentHandoff(id: "ho_route", targetSessionID: firstSession.id,
            tabID: SidebarItemID(rawValue: "si_handoff"), kind: .shared)
        fixture.host.handoffOccurred(handoff)
        let line = try #require(await firstInbox.waitForLine {
            HandoffLineInbox.isNotification($0, method: "notifications/crab/handoff")
        },
            "Timed out waiting for handoff notice. Lines: \(firstInbox.snapshot())")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let params = try #require(object["params"] as? [String: String])
        #expect(params == ["handoff_id": "ho_route", "tab_id": "si_handoff", "kind": "shared"])
        try await Task.sleep(for: .milliseconds(100))
        #expect(!secondInbox.snapshot().contains {
            HandoffLineInbox.isNotification($0, method: "notifications/crab/handoff")
        })

        let turn = PersonTurn(id: "pt_notice", conversationID: "co_notice", sessionID: firstSession.id,
            question: "private question", context: PersonTurnContext(kind: .selection,
                tabID: SidebarItemID(rawValue: "si_turn"), documentVersion: 1,
                url: "https://private.example/", text: "private page text"))
        fixture.host.personTurnQueued(turn)
        let turnLine = try #require(await firstInbox.waitForLine {
            HandoffLineInbox.isNotification($0, method: "notifications/crab/person_turn")
        },
            "Timed out waiting for person-turn notice. Lines: \(firstInbox.snapshot())")
        let turnObject = try #require(try JSONSerialization.jsonObject(with: Data(turnLine.utf8)) as? [String: Any])
        #expect(try #require(turnObject["params"] as? [String: String]) == ["turn_id": "pt_notice"])
        let personNotice = try #require(await fixture.notices.waitForNotice { notice in
            if case .personTurnCreated(let payload) = notice { return payload.turnID == "pt_notice" }
            return false
        }, "Timed out waiting for typed person-turn notice. Notices: \(fixture.notices.snapshot())")
        #expect(personNotice == .personTurnCreated(AgentPersonTurnNotice(
            turnID: "pt_notice", conversationID: "co_notice", tabID: SidebarItemID(rawValue: "si_turn"),
            sessionID: firstSession.id, occurredAt: turn.createdAt)))

        fixture.host.handoffOccurred(AgentHandoff(id: "ho_unknown", targetSessionID: "as_unknown",
            tabID: SidebarItemID(rawValue: "si_unknown"), kind: .resumed))
        #expect(fixture.host.disconnectAgentClient(sessionID: firstSession.id))
        _ = try #require(await fixture.notices.waitForNotice { notice in
            if case .sessionEnded(let sessionID) = notice { return sessionID == firstSession.id }
            return false
        }, "Timed out waiting for session-ended notice. Notices: \(fixture.notices.snapshot())")
        fixture.host.handoffOccurred(AgentHandoff(id: "ho_ended", targetSessionID: firstSession.id,
            tabID: SidebarItemID(rawValue: "si_ended"), kind: .returned))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!secondInbox.snapshot().contains { $0.contains("si_unknown") || $0.contains("si_ended") })
        #expect(fixture.notices.snapshot().contains(.handoffCreated(handoff)))
        #expect(fixture.notices.snapshot().contains(.sessionEnded(sessionID: firstSession.id)))
        #expect(fixture.host.disconnectAgentClient(sessionID: secondSession.id))
    }
}
