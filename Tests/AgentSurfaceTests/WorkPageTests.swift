import BaseKit
import Foundation
import Testing

@testable import AgentSurface

private final class WorkWireCapture: MCPChannel {
    var onLine: ((String) -> Void)?
    var onClose: (() -> Void)?
    var lines: [String] = []
    func send(_ line: String) { lines.append(line) }
}

@Suite("Work pages preserve membership and bound the complete wire response")
struct WorkPageTests {
    private struct Page: Decodable {
        var items: [WorkItem]
        var count: Int
        var next_cursor: String?
        var has_more: Bool
    }
    private func item(_ index: Int, session: String = "session-a", summary: String = "Prepared") throws -> WorkItem {
        let date = Date(timeIntervalSince1970: Double(index))
        var result = WorkItem(authorSessionID: session, title: "Work \(index)", at: date)
        try result.submit(title: "Work \(index)", summary: summary, tabIDs: [], at: date)
        return result
    }
    private func page(_ result: ToolResult) throws -> Page {
        try JSONDecoder().decode(Page.self, from: Data(result.data.utf8))
    }

    @Test("updates cannot reorder a snapshot; deletion skips safely and new work needs a fresh listing")
    func mutableWorkSnapshot() throws {
        let pager = WorkPages()
        var work = try (0..<7).map { try item($0) }
        let original = work.map(\.id)
        let first = try page(pager.result(work: Array(work.reversed()), sessionID: "session-a", limit: 2, cursor: nil))
        var ids = first.items.map(\.id)
        try work[0].review(.approve, at: Date(timeIntervalSince1970: 10_000))
        work.removeAll { $0.id == original[3] }
        work.append(try item(-1))
        var cursor = first.next_cursor
        while let next = cursor {
            let part = try page(pager.result(work: work.sorted { $0.updatedAt > $1.updatedAt }, sessionID: "session-a", limit: 2, cursor: next))
            ids += part.items.map(\.id)
            #expect(part.count == part.items.count && part.has_more == (part.next_cursor != nil))
            cursor = part.next_cursor
        }
        #expect(ids == original.filter { $0 != original[3] })
        #expect(Set(ids).count == ids.count)
        let fresh = try page(pager.result(work: work, sessionID: "session-a", limit: 50, cursor: nil))
        let newID = try #require(work.last?.id)
        #expect(fresh.items.map(\.id).contains(newID))
    }

    @Test("cursors reject another session, tampering and another host key")
    func scopedCursor() throws {
        let pager = WorkPages(), work = try (0..<3).map { try item($0) }
        let first = try page(pager.result(work: work, sessionID: "session-a", limit: 1, cursor: nil))
        let cursor = try #require(first.next_cursor)
        let other = try [item(9, session: "session-b")]
        #expect(throws: WorkPageError.invalidCursor) { try pager.result(work: other, sessionID: "session-b", limit: 1, cursor: cursor) }
        #expect(throws: WorkPageError.invalidCursor) { try pager.result(work: work, sessionID: "session-a", limit: 1, cursor: cursor + "x") }
        #expect(throws: WorkPageError.invalidCursor) { try WorkPages().result(work: work, sessionID: "session-a", limit: 1, cursor: cursor) }
        #expect(throws: WorkPageError.invalidResults) { try pager.result(work: work + other, sessionID: "session-a", limit: 1, cursor: nil) }
    }

    @Test("an entirely deleted snapshot terminates without looping or importing new items")
    func deletedSnapshot() throws {
        let pager = WorkPages(), work = try (0..<3).map { try item($0) }
        let first = try page(pager.result(work: work, sessionID: "session-a", limit: 1, cursor: nil))
        let last = try page(pager.result(work: [item(50)], sessionID: "session-a", limit: 1, cursor: first.next_cursor))
        #expect(last.items.isEmpty && !last.has_more && last.next_cursor == nil)
    }

    @Test("maximum fields and escaping fit every nested response, including the actual string request ID")
    func worstEscapedWire() throws {
        for pattern in ["\u{0}", "\\", "\"", "\n🦀"] {
            func filled(_ bytes: Int) -> String {
                String(repeating: pattern, count: bytes / pattern.utf8.count) + String(repeating: "x", count: bytes % pattern.utf8.count)
            }
            var work: [WorkItem] = []
            for index in 0..<15 {
                var entry = WorkItem(authorSessionID: "session-a", title: "Work", at: Date(timeIntervalSince1970: Double(index)))
                try entry.submit(title: "a" + String(repeating: "\u{0301}", count: 2_047), summary: filled(32_768), tabIDs: [],
                    sourceEvidence: WorkSourceEvidence(url: filled(8_192), quotes: Array(repeating: filled(1_024), count: 4), capturedAt: Date()))
                try entry.review(.requestChanges, comment: filled(8_192))
                work.append(entry)
            }
            let pager = WorkPages(), capture = WorkWireCapture(), rows = work
            let server = MCPServer(identity: .init(name: "test", version: "1"), tools: ToolCatalog.all) { _, arguments in
                try MCPToolWire.text(pager.result(work: rows, sessionID: "session-a", limit: 50, cursor: arguments["cursor"]))
            }
            let requestID = String(repeating: "id\"\\\n🦀", count: 100)
            let request: [String: Any] = ["jsonrpc": "2.0", "id": requestID, "method": "tools/call", "params": ["name": "list_work", "arguments": [:]]]
            server.receive(String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self), from: capture)
            let line = try #require(capture.lines.first)
            #expect(line.utf8.count + 1 <= WorkPages.maximumResponseBytes)
            let response = try MCPResponse.decode(line)
            #expect(response.id == .string(requestID))
            guard case .object(let result)? = response.result,
                  case .array(let content)? = result["content"],
                  case .object(let block)? = content.first,
                  case .string(let text)? = block["text"] else { Issue.record("Missing work page"); continue }
            let payload = try JSONDecoder().decode(ToolResult.self, from: Data(text.utf8))
            let parsed = try page(payload)
            #expect(payload.provenance == .pageContent)
            #expect(!parsed.items.isEmpty && parsed.items.count < 15 && parsed.next_cursor != nil)
            #expect(result["isError"] == nil)
        }
    }

    @Test("valid 500-item cursor snapshots stay bounded and every item is returned exactly once")
    func maximumSnapshot() throws {
        let pager = WorkPages(), work = try (0..<500).map { try item($0) }
        var cursor: String?, ids: [String] = []
        repeat {
            let result = try pager.result(work: work, sessionID: "session-a", limit: 50, cursor: cursor)
            let part = try page(result)
            ids += part.items.map(\.id)
            #expect(try MCPToolWire.byteCount(result) <= WorkPages.maximumResponseBytes)
            cursor = part.next_cursor
            #expect((cursor?.utf8.count ?? 0) <= WorkPages.maximumCursorBytes)
        } while cursor != nil
        #expect(ids == work.map(\.id))
    }

    @Test("tool output backstop refuses oversized escaped payloads while later requests still work")
    func finalWireBackstop() throws {
        let capture = WorkWireCapture()
        let server = MCPServer(identity: .init(name: "test", version: "1"), tools: ToolCatalog.all) { _, _ in
            String(repeating: "\"", count: MCPToolWire.maximumMessageBytes)
        }
        server.receive(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_work"}}"#, from: capture)
        let response = try MCPResponse.decode(try #require(capture.lines.first))
        guard case .object(let result)? = response.result else { Issue.record("Missing refusal"); return }
        #expect(result["isError"] == .bool(true))
        // G1: the backstop's refusal is itself classified. The call was fine and the reply was too
        // big, so the code says which of the two happened and the retryable says the honest thing:
        // a narrower ask on the same session can succeed.
        guard case .object(let structured)? = result["structuredContent"] else {
            Issue.record("Missing backstop classification"); return
        }
        #expect(structured["code"] == .string("reply_too_large"))
        #expect(structured["retryable"] == .bool(true))
        // #15: the failure-path truncation names where it stopped, in bytes, so the caller knows
        // how far past the limit it asked instead of only being told to ask for less.
        guard case .object(let loss)? = structured["loss"] else {
            Issue.record("the backstop must name what it truncated"); return
        }
        #expect(loss["resource"] == .string("reply"))
        #expect(loss["extent"] == .string("partial"))
        #expect(loss["boundary"] == .number(Double(MCPToolWire.maximumMessageBytes)))
        #expect(loss["unit"] == .string("bytes"))
        #expect(capture.lines[0].utf8.count + 1 <= MCPToolWire.maximumMessageBytes)
        server.receive(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#, from: capture)
        #expect(try MCPResponse.decode(capture.lines[1]).id == .int(2))
        let hugeID = MCPID.string(String(repeating: "i", count: MCPToolWire.maximumMessageBytes))
        let refusal = MCPToolWire.boundedLine(text: "x", isError: false, id: hugeID)
        #expect(refusal.utf8.count + 1 <= MCPToolWire.maximumMessageBytes)
        #expect(try MCPResponse.decode(refusal).id == .null)
    }

    @Test("work title and list schema enforce byte budgets as well as grapheme counts")
    func schemaAndTitleBounds() throws {
        #expect(try ToolCatalog.validate("list_work", arguments: [:]).get() == ["limit": "20"])
        for value in ["0", "51", "x"] {
            guard case .failure = ToolCatalog.validate("list_work", arguments: ["limit": value]) else { Issue.record("Invalid limit accepted"); continue }
        }
        let longTitle = "a" + String(repeating: "\u{0301}", count: 2_048)
        #expect(longTitle.count == 1 && longTitle.utf8.count > 4_096)
        var work = WorkItem(authorSessionID: "session-a", title: "Work")
        #expect(throws: WorkItemError.invalidTitle) { try work.submit(title: longTitle, summary: "Done", tabIDs: []) }
        guard case .failure = ToolCatalog.validate("submit_work", arguments: ["title": longTitle, "summary": "Done"]) else { Issue.record("Oversized grapheme accepted"); return }
    }
}
