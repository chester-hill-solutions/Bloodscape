import XCTest

@testable import BaseKit

/// ⌘K's ordering hint. These tests pin the three properties the palette relies on: a used command
/// outranks an unused one, frequency and recency both count, and the ordering survives a relaunch.
final class CommandUsageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testRecordingCountsInvocationsAndStampsThem() {
        var usage = CommandUsage()
        let id = CommandID("cmd.newTab")
        usage.record(id, at: now)
        usage.record(id, at: now.addingTimeInterval(60))

        XCTAssertEqual(usage.counts[id], 2)
        XCTAssertEqual(usage.lastUsed[id], now.addingTimeInterval(60))
    }

    func testAnythingEverUsedOutranksSomethingNeverUsed() {
        var usage = CommandUsage()
        usage.record(CommandID("cmd.newTab"), at: now.addingTimeInterval(-400 * 86_400))
        XCTAssertGreaterThan(usage.score(for: CommandID("cmd.newTab"), now: now), 0)
        XCTAssertEqual(usage.score(for: CommandID("cmd.closeTab"), now: now), 0)
    }

    func testMoreFrequentWinsAtEqualRecency() {
        var usage = CommandUsage()
        for _ in 0..<3 { usage.record(CommandID("cmd.newTab"), at: now) }
        usage.record(CommandID("cmd.closeTab"), at: now)
        XCTAssertGreaterThan(
            usage.score(for: CommandID("cmd.newTab"), now: now),
            usage.score(for: CommandID("cmd.closeTab"), now: now)
        )
    }

    func testMoreRecentWinsAtEqualFrequency() {
        var usage = CommandUsage()
        for _ in 0..<2 { usage.record(CommandID("cmd.newTab"), at: now.addingTimeInterval(-30 * 86_400)) }
        for _ in 0..<2 { usage.record(CommandID("cmd.closeTab"), at: now) }
        XCTAssertGreaterThan(
            usage.score(for: CommandID("cmd.closeTab"), now: now),
            usage.score(for: CommandID("cmd.newTab"), now: now)
        )
    }

    /// The encoded form must use raw strings, not Swift's alternating-array dictionary encoding:
    /// the file is meant to be legible and stable across Swift versions.
    func testCodingKeepsCommandIDsAndWritesRawKeys() throws {
        var usage = CommandUsage()
        usage.record(CommandID("cmd.takeOverTab"), at: now)
        let data = try JSONEncoder().encode(usage)
        let text = String(decoding: data, as: UTF8.self)

        XCTAssertTrue(text.contains("cmd.takeOverTab"), "keys are command ids, not array positions")
        let decoded = try JSONDecoder().decode(CommandUsage.self, from: data)
        XCTAssertEqual(decoded, usage)
    }

    func testStoreRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("command-usage-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        var usage = CommandUsage()
        usage.record(CommandID("cmd.shareTabWithAgent"), at: now)
        CommandUsageStore(url: url).save(usage)

        XCTAssertEqual(CommandUsageStore(url: url).load(), usage)
    }

    /// Losing this file costs a slightly worse ordering, never data — so corruption degrades to the
    /// empty ordering instead of failing or crashing.
    func testCorruptStoreDegradesToEmpty() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("command-usage-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not json".utf8).write(to: url)

        XCTAssertEqual(CommandUsageStore(url: url).load(), .empty)
        XCTAssertEqual(CommandUsageStore(url: url.appendingPathExtension("missing")).load(), .empty)
    }
}
