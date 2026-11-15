import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// The journal is the readable half of the record (`AGENT-SURFACE.md` §8/§10): the audit digest says
/// *that* a call happened, this says *what* it was given and *what* came back — redacted, capped, and
/// kept for a short window. These tests are about the three properties that make it safe to keep at
/// all: it is redacted where it is written, it is bounded regardless of how large a page read was, and
/// it belongs to exactly one session.
@Suite("Agent journal — the readable record")
struct AgentJournalTests {

    private func directory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-journal-\(UUID().uuidString.prefix(8))")
    }

    private func entry(
        callID: String = UUID().uuidString,
        session: String = "as_test",
        tool: String = "click",
        arguments: [String: String] = ["tab_id": "si_1"],
        preview: String? = #"{"ok":true}"#,
        steps: [AgentJournalStep]? = nil,
        outcome: AuditEntry.Outcome = .allowed
    ) -> AgentJournalEntry {
        AgentJournalEntry(
            callID: callID,
            sessionID: session,
            tool: tool,
            startedAtMs: 1_700_000_000_000,
            durationMs: 12,
            outcome: outcome,
            arguments: arguments,
            resultPreview: preview,
            steps: steps
        )
    }

    private func stored(_ journal: AgentJournal, session: String = "as_test") throws -> String {
        try String(contentsOf: journal.fileURL(for: session), encoding: .utf8)
    }

    // MARK: Round trip

    @Test("a recorded call comes back with its call id, tool and outcome")
    func roundTrip() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)

        try journal.record(entry(callID: "call-1"))
        try journal.record(entry(callID: "call-2", tool: "navigate"))

        let read = journal.entries(sessionID: "as_test", limit: 20)
        #expect(read.entries.map(\.callID) == ["call-1", "call-2"], "oldest first, the order it happened")
        #expect(read.entries.first?.tool == "click")
        #expect(read.entries.first?.outcome == .allowed)
        #expect(read.isTruncated == false)
    }

    @Test("one session's journal is never another's")
    func sessionIsolation() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)

        try journal.record(entry(session: "as_a", tool: "open_tab"))
        try journal.record(entry(session: "as_b", tool: "click"))

        #expect(journal.entries(sessionID: "as_a").entries.map(\.tool) == ["open_tab"])
        #expect(journal.entries(sessionID: "as_b").entries.map(\.tool) == ["click"])
    }

    @Test("a read returns the newest page and says that older entries exist")
    func boundedRead() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)
        for index in 0..<5 { try journal.record(entry(callID: "call-\(index)")) }

        let read = journal.entries(sessionID: "as_test", limit: 2)
        #expect(read.entries.map(\.callID) == ["call-3", "call-4"])
        #expect(read.isTruncated, "older entries exist beyond the page")
    }

    // MARK: Redaction

    @Test("credentials are redacted at write, by shape and by key")
    func redactsAtWrite() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)

        try journal.record(entry(
            tool: "type_text",
            arguments: [
                "text": "Authorization: Bearer abcdefghijklmnopqrst",
                "api_key": "sk_live_abcdefghijklmnopqrst",
                "tab_id": "si_1",
            ],
            preview: "Authorization: Bearer abcdefghijklmnopqrst token eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijklmnop"
        ))

        let text = try stored(journal)
        #expect(!text.contains("abcdefghijklmnopqrst"), "a bearer token never reaches the file")
        #expect(!text.contains("sk_live_abcdefghijklmnopqrst"), "a key-shaped value never reaches it either")
        #expect(!text.contains("eyJhbGciOiJIUzI1NiJ9"), "and neither does a JWT")
        #expect(text.contains("si_1"), "the tab id is still there — that is the useful part")
        #expect(!text.contains("Bearer"), "typed characters are not stored at all, whatever they look like")
    }

    @Test("typed characters are never stored, because a search box and a password field look alike")
    func typedTextIsNotStored() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)

        try journal.record(entry(
            tool: "type_text",
            arguments: ["element_id": "eh_1", "text": "hunter2"]
        ))

        let text = try stored(journal)
        #expect(!text.contains("hunter2"), "an unremarkable password is the case a shape rule misses")
        #expect(text.contains("eh_1"), "the target is kept, so the record still says where it went")
        #expect(text.contains("redacted 7 bytes"), "and how much was entered")
    }

    @Test("filled text is never journalled, including refused calls")
    func filledTextIsNotStored() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)
        for outcome in [AuditEntry.Outcome.allowed, .denied] {
            try journal.record(entry(tool: "fill", arguments: ["handle": "eh_1", "text": "private draft 🦀"],
                                     outcome: outcome))
        }
        let text = try stored(journal)
        #expect(!text.contains("private draft"))
        let records = journal.entries(sessionID: "as_test").entries
        #expect(records.count == 2)
        #expect(records.allSatisfy { $0.arguments["text"] == "[redacted 18 bytes]" })
        #expect(records.allSatisfy { $0.arguments["handle"] == "eh_1" })
    }

    @Test("a written field value is removed by key, not inspected")
    func redactsWrittenValues() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)

        try journal.record(entry(
            tool: "set_field",
            arguments: ["selector": "#password", "value": "hunter2"]
        ))

        let text = try stored(journal)
        #expect(!text.contains("hunter2"), "the value a field write carried is never journalled")
        #expect(text.contains("#password"), "the selector that names the field is")
    }

    @Test("redaction is bounded by the scan limit, not by the size of the result")
    func redactionIsBounded() throws {
        // The naive version scans the whole value with an identifier regex; on this input it is
        // quadratic and effectively hangs the call. The bound is what makes it a constant.
        let filler = String(repeating: "x", count: 4 * 1024 * 1024)
        let token = "Authorization: Bearer " + String(repeating: "A", count: 40)
        let input = token + filler + token

        let started = Date()
        let measured = JournalRedaction.redactMeasuring(input)
        let elapsed = Date().timeIntervalSince(started)

        #expect(measured.cost.inputBytes == input.utf8.count)
        #expect(measured.cost.scannedBytes == JournalRedaction.scanLimit, "only the bounded prefix is scanned")
        #expect(!measured.text.contains(String(repeating: "A", count: 40)))
        // The second copy is past the scan limit, so it is not in the stored value at all.
        #expect(!measured.text.contains(token))
        #expect(elapsed < 2, "bounded work, not a scan of four megabytes")
    }

    @Test("a multi-megabyte result becomes a small journal file")
    func largeResultStaysSmall() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)

        try journal.record(entry(preview: String(repeating: "x", count: 4 * 1024 * 1024)))

        let attributes = try FileManager.default.attributesOfItem(atPath: journal.fileURL(for: "as_test").path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        #expect(size < 64 * 1024, "the preview is capped, so the file is bounded by the cap")
        let read = journal.entries(sessionID: "as_test")
        #expect(read.entries.first?.isTruncated == true, "and it says it was cut")
    }

    // MARK: Permissions and retention

    @Test("the journal directory and file are private to the user")
    func permissions() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)
        try journal.record(entry())

        let manager = FileManager.default
        let directoryMode = (try manager.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)?.intValue
        let fileMode = (try manager.attributesOfItem(atPath: journal.fileURL(for: "as_test").path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(directoryMode == 0o700)
        #expect(fileMode == 0o600)
    }

    @Test("pruning removes expired journals and keeps the newest")
    func prunesExpired() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir, retention: 24 * 60 * 60, maximumSessions: 10)
        for index in 0..<4 { try journal.record(entry(session: "as_\(index)")) }

        let old = Date().addingTimeInterval(-10 * 24 * 60 * 60)
        for index in 0..<2 {
            try FileManager.default.setAttributes(
                [.modificationDate: old],
                ofItemAtPath: journal.fileURL(for: "as_\(index)").path
            )
        }

        #expect(journal.prune() == 2)
        #expect(!FileManager.default.fileExists(atPath: journal.fileURL(for: "as_0").path))
        #expect(FileManager.default.fileExists(atPath: journal.fileURL(for: "as_3").path))
    }

    @Test("pruning keeps only the newest sessions when the cap is reached")
    func prunesByCount() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir, retention: 365 * 24 * 60 * 60, maximumSessions: 2)
        for index in 0..<4 {
            try journal.record(entry(session: "as_\(index)"))
            // Distinct modification times, so "newest" is a fact rather than a tie.
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(TimeInterval(index))],
                ofItemAtPath: journal.fileURL(for: "as_\(index)").path
            )
        }

        #expect(journal.prune() == 2)
        #expect(FileManager.default.fileExists(atPath: journal.fileURL(for: "as_2").path))
        #expect(FileManager.default.fileExists(atPath: journal.fileURL(for: "as_3").path))
        #expect(!FileManager.default.fileExists(atPath: journal.fileURL(for: "as_0").path))
    }

    // MARK: Export

    @Test("the export is a standard span shape, not a bespoke one")
    func spanExport() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)
        try journal.record(entry(callID: "call-1", tool: "open_tab"))

        let span = try #require(journal.spans(sessionID: "as_test").first)
        #expect(span.traceID == "as_test")
        #expect(span.spanID == "call-1")
        #expect(span.name == "open_tab")
        #expect(span.startTimeUnixNano == 1_700_000_000_000 * 1_000_000)
        #expect(span.status.code == "OK")
        #expect(span.attributes["crab.tool"] == "open_tab")

        let encoded = try JSONEncoder().encode(span)
        let json = String(decoding: encoded, as: UTF8.self)
        #expect(json.contains("start_time_unix_nano"))
        #expect(json.contains("span_id"))
    }

    @Test("a failed call exports an error status")
    func failedSpan() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)
        try journal.record(entry(outcome: .failed))

        #expect(journal.spans(sessionID: "as_test").first?.status.code == "ERROR")
    }

    // MARK: Composite

    @Test("a run is one record naming its steps")
    func runIsOneRecord() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = AgentJournal(directory: dir)
        try journal.record(entry(
            tool: "run",
            arguments: ["steps": "[{\"tool\":\"open_tab\"}]"],
            steps: [
                AgentJournalStep(index: 0, tool: "open_tab", ok: true),
                AgentJournalStep(index: 1, tool: "click", ok: false, detail: "No such element."),
            ]
        ))

        let read = journal.entries(sessionID: "as_test")
        #expect(read.entries.count == 1, "one call, one row")
        #expect(read.entries.first?.steps?.map(\.tool) == ["open_tab", "click"])
        #expect(read.entries.first?.arguments["steps"] == nil, "the raw envelope is not recorded twice")
    }
}

// MARK: - The agent's own view

@MainActor
@Suite("Agent journal — the agent can read its own record")
struct AgentJournalSurfaceTests {

    private func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-journal-surface-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeState() -> AgentSurfaceState {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        workspace.windows[0].spaces.append(Space(title: "Agent", profileID: agentProfile))
        return AgentSurfaceState(
            workspace: workspace,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            activeWindowID: workspace.windows[0].id
        )
    }

    private func makeHost(directory: URL, state: AgentSurfaceState) -> AgentSurfaceHost {
        AgentSurfaceHost(
            configuration: .init(
                supportDirectory: directory,
                socketPath: directory.appendingPathComponent("agent.sock").path,
                waitForCDPPort: false
            ),
            stateProvider: { state }
        )
    }

    private struct JournalPayload: Decodable {
        struct Entry: Decodable {
            var callID: String
            var tool: String
            var outcome: String
            var arguments: [String: String]

            enum CodingKeys: String, CodingKey {
                case tool, outcome, arguments
                case callID = "call_id"
            }
        }
        var entries: [Entry]
        var isTruncated: Bool

        enum CodingKeys: String, CodingKey {
            case entries
            case isTruncated = "is_truncated"
        }
    }

    private func payload(_ reply: String) throws -> JournalPayload {
        let result = try JSONDecoder().decode(ToolResult.self, from: Data(reply.utf8))
        return try JSONDecoder().decode(JournalPayload.self, from: Data(result.data.utf8))
    }

    @Test("get_journal returns the caller's own completed calls, with the id the result carried")
    func readsOwnCalls() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = makeHost(directory: directory, state: makeState())

        _ = try host.call("list_spaces", arguments: [:], transport: .stdio, sessionID: "as_a")
        let reply = try host.call("get_journal", arguments: [:], transport: .stdio, sessionID: "as_a")

        let journal = try payload(reply)
        #expect(journal.entries.map(\.tool) == ["list_spaces"], "the journal call itself is not in its own reply")
        let entry = try #require(journal.entries.first)
        #expect(!entry.callID.isEmpty, "the id ties the row to the audit line and the result")
        #expect(entry.outcome == "allowed")

        // The join the issue asks for: the digest row carries the same id, so a reader can move
        // between the readable record and the tamper-evident one without matching timestamps.
        let audit = AuditLog.load(from: directory.appendingPathComponent("audit.jsonl"))
        let line = audit.entries.first { $0.tool == "list_spaces" }
        #expect(line?.callID == entry.callID)
    }

    @Test("an audit line written before call_id existed still decodes")
    func auditLineWithoutCallID() throws {
        let json = #"{"argumentsDigest":"d","initiator":"agent","outcome":"allowed","targetIDs":[],"timestamp":"2026-01-01T00:00:00.000Z","tool":"list_spaces","transport":"stdio"}"#
        let entry = try JSONDecoder().decode(AuditEntry.self, from: Data(json.utf8))
        #expect(entry.callID == nil)
    }

    @Test("get_journal never shows another session's calls")
    func otherSessionsAreInvisible() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = makeHost(directory: directory, state: makeState())

        _ = try host.call("list_spaces", arguments: [:], transport: .stdio, sessionID: "as_a")
        let reply = try host.call("get_journal", arguments: [:], transport: .stdio, sessionID: "as_b")

        #expect(try payload(reply).entries.isEmpty)
    }

    @Test("a denial is journalled with its outcome, so an agent can see what it was refused")
    func denialsAreJournalled() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = makeHost(directory: directory, state: makeState())

        // `navigate:file` is not in the default grant: the call is refused, and the refusal is the
        // most useful row in the journal.
        do {
            _ = try host.call(
                "navigate",
                arguments: ["tab_id": "si_missing", "url": "file:///etc/hosts"],
                transport: .stdio,
                sessionID: "as_a"
            )
            Issue.record("expected the file navigation to be denied")
        } catch {
            // Expected: the denial is the point.
        }

        let reply = try host.call("get_journal", arguments: [:], transport: .stdio, sessionID: "as_a")
        let entry = try #require(try payload(reply).entries.first)
        #expect(entry.tool == "navigate")
        #expect(entry.outcome == "denied")
        #expect(entry.arguments["url"] == "file:///etc/hosts", "the destination is kept; it is not a credential")
    }

    @Test("the journal is capped, and it says so rather than pretending the page was the whole record")
    func saysWhenItWasCut() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = makeHost(directory: directory, state: makeState())

        for _ in 0..<3 {
            _ = try host.call("list_spaces", arguments: [:], transport: .stdio, sessionID: "as_a")
        }
        let reply = try host.call("get_journal", arguments: ["limit": "2"], transport: .stdio, sessionID: "as_a")
        let journal = try payload(reply)
        #expect(journal.entries.count == 2)
        #expect(journal.isTruncated)
    }
}
