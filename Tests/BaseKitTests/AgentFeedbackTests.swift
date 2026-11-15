import BaseKit
import EngineBridge
import Foundation
import Testing

@Suite("Agent feedback is a bounded, local product report")
struct AgentFeedbackTests {
    private func store(limit: Int = 500) -> AgentFeedbackStore {
        AgentFeedbackStore(fileURL: URL(fileURLWithPath: "/dev/null"), limit: limit)
    }

    @Test("appending stores a trimmed report, newest first, and assigns an id")
    func append() throws {
        var store = store()
        let first = try store.append(sessionID: "as_1", area: .mcp, severity: .blocker,
                                     message: "  grep_page returns a stale cursor  ")
        let second = try store.append(sessionID: "as_2", area: .tooling, severity: .suggestion,
                                      message: "Consider a batch read", tool: "get_page_text",
                                      suggestion: "Allow two tabs in one call")
        #expect(store.entries.map(\.id) == [second.id, first.id])
        #expect(first.message == "grep_page returns a stale cursor")
        #expect(second.tool == "get_page_text")
        #expect(second.suggestion == "Allow two tabs in one call")
        #expect(store.recent(sessionID: "as_1").map(\.id) == [first.id])
    }

    @Test("empty and over-limit reports are refused rather than truncated")
    func validation() {
        var store = store()
        #expect(throws: AgentFeedbackError.emptyMessage) {
            try store.append(sessionID: "s", area: .other, severity: .friction, message: "  \n ")
        }
        let long = String(repeating: "x", count: AgentFeedbackLimits.maximumMessageCharacters + 1)
        #expect(throws: AgentFeedbackError.messageTooLong(characters: long.count)) {
            try store.append(sessionID: "s", area: .other, severity: .friction, message: long)
        }
        // A grapheme cluster can be one Character and many bytes: a family emoji is ~25 bytes, so
        // 1,000 of them stay under the character limit and exceed the byte limit. That is the only
        // way to reach the byte guard once the character guard exists, and it is a real report shape.
        let manyBytes = String(repeating: "👨‍👩‍👧‍👦", count: 1_000)
        #expect(manyBytes.count <= AgentFeedbackLimits.maximumMessageCharacters)
        #expect(throws: AgentFeedbackError.messageTooLarge(bytes: manyBytes.utf8.count)) {
            try store.append(sessionID: "s", area: .other, severity: .friction, message: manyBytes)
        }
        let longSuggestion = String(repeating: "y", count: AgentFeedbackLimits.maximumSuggestionCharacters + 1)
        #expect(throws: AgentFeedbackError.suggestionTooLong(characters: longSuggestion.count)) {
            try store.append(sessionID: "s", area: .other, severity: .friction,
                             message: "ok", suggestion: longSuggestion)
        }
        let longTool = String(repeating: "t", count: AgentFeedbackLimits.maximumToolNameCharacters + 1)
        #expect(throws: AgentFeedbackError.toolNameTooLong(characters: longTool.count)) {
            try store.append(sessionID: "s", area: .other, severity: .friction,
                             message: "ok", tool: longTool)
        }
        #expect(store.entries.isEmpty, "a refused report must not be stored")
    }

    @Test("the log is bounded and removal is by id")
    func boundsAndRemoval() throws {
        var store = store(limit: 3)
        var entries: [AgentFeedback] = []
        for index in 0..<5 {
            entries.append(try store.append(sessionID: "s", area: .other, severity: .friction,
                                            message: "Report \(index)",
                                            at: Date(timeIntervalSince1970: TimeInterval(index))))
        }
        #expect(store.entries.map(\.message) == ["Report 4", "Report 3", "Report 2"])
        let removed = try #require(store.entries.first)
        let firstRemoval = store.remove(id: removed.id)
        let secondRemoval = store.remove(id: removed.id)
        #expect(firstRemoval && !secondRemoval)
        store.removeAll()
        #expect(store.entries.isEmpty)
    }

    @Test("search matches message, tool, suggestion and the fixed vocabularies")
    func search() throws {
        var store = store()
        try store.append(sessionID: "s", area: .mcp, severity: .blocker,
                         message: "The cursor jumps after a re-render", tool: "get_page_text")
        try store.append(sessionID: "s", area: .docs, severity: .suggestion,
                         message: "Explain the capability list", suggestion: "Add an example")
        #expect(store.search("CURSOR").count == 1)
        #expect(store.search("get_page").count == 1)
        #expect(store.search("example").count == 1)
        #expect(store.search("blocker").count == 1)
        #expect(store.search("").count == 2)
    }

    @Test("round-trips through disk and tolerates a corrupt file")
    func persistence() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("feedback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("agent-feedback.json")

        var store = AgentFeedbackStore(fileURL: file)
        try store.append(sessionID: "as_1", area: .browser, severity: .friction,
                         message: "The error page's Go Back is hard to find")
        try store.save()

        let loaded = AgentFeedbackStore.load(from: file)
        #expect(loaded.entries.map(\.message) == ["The error page's Go Back is hard to find"])
        #expect(loaded.entries.first?.area == .browser)

        try Data("not json".utf8).write(to: file)
        #expect(AgentFeedbackStore.load(from: file).entries.isEmpty)
    }

    @Test("the copied form is a stable, readable report")
    func plainText() throws {
        var store = AgentFeedbackStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let entry = try store.append(
            sessionID: "as_1", area: .mcp, severity: .friction,
            message: "Two tools disagree about the same cursor",
            tool: "get_page_text", suggestion: "Share one cursor type",
            environment: "crab-mcp 0.1 · macOS 14.6",
            at: Date(timeIntervalSince1970: 0)
        )
        let text = entry.plainText
        #expect(text.contains("[friction] mcp"))
        #expect(text.contains("tool: get_page_text"))
        #expect(text.contains("Two tools disagree"))
        #expect(text.contains("suggestion: Share one cursor type"))
        #expect(text.contains("session: as_1"))
        #expect(entry.displaySummary == "Two tools disagree about the same cursor")
    }

    /// The model's privacy claim is structural: there is no field a URL or page title could occupy.
    /// A behavioural assertion cannot prove a missing field, so this pins the encoded keys instead —
    /// if one is ever added, the test fails and the decision has to be made on purpose.
    @Test("the stored shape has no page-content fields")
    func encodedShape() throws {
        var store = AgentFeedbackStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let entry = try store.append(sessionID: "s", area: .other, severity: .friction, message: "x")
        let data = try JSONEncoder().encode(entry)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let expected: Set<String> = [
            "id", "createdAt", "sessionID", "profileID", "area", "severity",
            "message", "tool", "suggestion", "environment",
        ]
        #expect(Set(object.keys).isSubset(of: expected))
    }
}
