import EngineBridge
import Testing

@testable import CefEngine

/// The console ring's bounds are the design: a page can log forever, and a buffer that follows it is
/// a leak. These tests pin both limits, the filter, and that the counts let a caller tell a tail from
/// a whole history.
@Suite("The console ring")
struct CefConsoleBufferTests {

    private func fill(_ buffer: inout CefConsoleBuffer, _ count: Int, level: EngineConsoleLevel = .info) {
        for index in 0..<count {
            buffer.append(level: level, message: "line \(index)", source: "app.js", line: index)
        }
    }

    @Test("the ring keeps the newest 200 messages and counts what it discarded")
    func keepsTheNewest() {
        var buffer = CefConsoleBuffer()
        fill(&buffer, 250)

        let log = buffer.snapshot(limit: 200, level: nil)
        #expect(log.entries.count == 200)
        #expect(log.total == 250)
        #expect(log.dropped == 50)
        #expect(log.entries.first?.message == "line 50", "the oldest survivors are the 51st message")
        #expect(log.entries.last?.message == "line 249")
    }

    @Test("a per-message cap keeps one giant dump from owning the budget")
    func capsOneMessage() throws {
        var buffer = CefConsoleBuffer()
        buffer.append(
            level: .error, message: String(repeating: "a", count: 10_000),
            source: "app.js", line: 1
        )

        let entry = try #require(buffer.snapshot(limit: 1, level: nil).entries.first)
        #expect(entry.message.utf8.count == CefConsoleBuffer.messageByteLimit + "…".utf8.count)
        #expect(entry.message.hasSuffix("…"))
    }

    @Test("the byte budget trims from the front even below the count cap")
    func byteBudgetTrims() {
        var buffer = CefConsoleBuffer()
        // 64 KiB budget with 2 KiB messages: 40 such messages is 80 KiB, so the oldest go.
        for index in 0..<40 {
            buffer.append(
                level: .info, message: String(repeating: "b", count: 2_000),
                source: "app.js", line: index
            )
        }
        let log = buffer.snapshot(limit: 200, level: nil)
        let retained = log.entries.reduce(0) { $0 + $1.message.utf8.count + $1.source.utf8.count }
        #expect(retained <= CefConsoleBuffer.byteBudget)
        #expect(log.dropped > 0)
    }

    @Test("the level filter is a floor, and matched says how many it hid")
    func filtersByLevel() {
        var buffer = CefConsoleBuffer()
        buffer.append(level: .info, message: "i", source: "a", line: 1)
        buffer.append(level: .warning, message: "w", source: "a", line: 2)
        buffer.append(level: .error, message: "e", source: "a", line: 3)

        let warnings = buffer.snapshot(limit: 10, level: .warning)
        #expect(warnings.entries.map(\.message) == ["w", "e"])
        #expect(warnings.matched == 2)
        #expect(warnings.total == 3)

        let limited = buffer.snapshot(limit: 1, level: .warning)
        #expect(limited.entries.map(\.message) == ["e"], "the newest match, not the oldest")
        #expect(limited.matched == 2)
    }

    @Test("clearing resets the counts, because a new document has no history")
    func clearingResets() {
        var buffer = CefConsoleBuffer()
        fill(&buffer, 3)
        buffer.clear()

        let log = buffer.snapshot(limit: 10, level: nil)
        #expect(log.entries.isEmpty)
        #expect(log.total == 0)
        #expect(log.dropped == 0)
        #expect(log.matched == 0)
    }
}
