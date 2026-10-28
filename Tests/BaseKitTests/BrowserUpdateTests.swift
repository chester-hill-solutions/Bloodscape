import Foundation
import Testing

@testable import BaseKit

@Suite("Browser update feed validation")
struct BrowserUpdateTests {
    private func feed(_ version: String = "0.2.0", download: String = "https://releases.example.test/CrabScape.zip") throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": version, "downloadURL": download, "notes": "Changes for review"])
    }

    @Test("numeric versions order components and normalize omitted parts without integer overflow")
    func numericVersionOrdering() throws {
        let one = try #require(BrowserVersion("1"))
        let oneFull = try #require(BrowserVersion("1.0.0"))
        let padded = try #require(BrowserVersion("01.02"))
        let normalized = try #require(BrowserVersion("1.2.0"))
        let nine = try #require(BrowserVersion("1.9.99"))
        let ten = try #require(BrowserVersion("1.10"))
        let beforeMajor = try #require(BrowserVersion("9.999.999"))
        let nextMajor = try #require(BrowserVersion("10"))
        let large = try #require(BrowserVersion("99999999999999999999999"))
        let larger = try #require(BrowserVersion("100000000000000000000000"))
        #expect(one == oneFull)
        #expect(padded == normalized)
        #expect(nine < ten)
        #expect(beforeMajor < nextMajor)
        #expect(large < larger)
    }

    @Test("version parser rejects malformed, prerelease and nonnumeric versions")
    func invalidVersions() {
        for raw in ["", "v1.2", "1.", ".1", "1..2", "1.2.3.4", "1.2-beta", "-1", " 1.2", "1.2 ", "١.٢"] {
            #expect(BrowserVersion(raw) == nil, "Invalid version: \(raw)")
        }
    }

    @Test("only a newer validated release is offered")
    func releaseOrdering() throws {
        let candidate = try BrowserUpdateChecker.decodeRelease(data: feed("0.2"), currentVersion: "0.1.9")
        let release = try #require(candidate)
        #expect(release.version == "0.2")
        #expect(release.downloadURL.scheme == "https")
        #expect(release.notes == "Changes for review")
        let equal = try BrowserUpdateChecker.decodeRelease(data: feed("1"), currentVersion: "1.0.0")
        let older = try BrowserUpdateChecker.decodeRelease(data: feed("1"), currentVersion: "2")
        #expect(equal == nil)
        #expect(older == nil)
    }

    @Test("download metadata must name a credential-free HTTPS destination")
    func unsafeDownloadsAreRefused() throws {
        for raw in ["http://example.test/app.zip", "file:///tmp/app.zip", "javascript:void(0)", "relative.zip", "https://user:secret@example.test/app.zip", "https://example.test/app.zip#fragment"] {
            #expect(throws: BrowserUpdateError.invalidDownloadURL) {
                try BrowserUpdateChecker.decodeRelease(data: feed(download: raw), currentVersion: "0.1")
            }
        }
    }

    @Test("missing and unsafe source configuration fail before making a network request")
    func noGuessedNetworkSource() async throws {
        await #expect(throws: BrowserUpdateError.notConfigured) {
            try await BrowserUpdateChecker.check(currentVersion: "0.1", feedURL: nil)
        }
        for raw in ["http://example.invalid/feed.json", "file:///tmp/feed.json", "https://user:secret@example.invalid/feed.json"] {
            await #expect(throws: BrowserUpdateError.invalidFeedURL) {
                try await BrowserUpdateChecker.check(currentVersion: "0.1", feedURL: URL(string: raw))
            }
        }
    }

    @Test("malformed feed fields and invalid versions fail explicitly")
    func malformedPayloads() throws {
        for raw in ["not json", "{}", "[]", "{\"version\":1,\"downloadURL\":true}", "{\"version\":\"1\",\"downloadURL\":\"https://example.test/app.zip\",\"notes\":23}"] {
            #expect(throws: BrowserUpdateError.invalidFeed) {
                try BrowserUpdateChecker.decodeRelease(data: Data(raw.utf8), currentVersion: "0.1")
            }
        }
        #expect(throws: BrowserUpdateError.invalidReleaseVersion) {
            try BrowserUpdateChecker.decodeRelease(data: feed("1.2-beta"), currentVersion: "0.1")
        }
        #expect(throws: BrowserUpdateError.invalidCurrentVersion) {
            try BrowserUpdateChecker.decodeRelease(data: feed(), currentVersion: "development")
        }
    }

    @Test("feed size is bounded before JSON decoding")
    func oversizedFeed() {
        #expect(throws: BrowserUpdateError.feedTooLarge) {
            try BrowserUpdateChecker.decodeRelease(data: Data(repeating: 32, count: 65_537), currentVersion: "0.1")
        }
    }
}
