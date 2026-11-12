import Foundation
import XCTest
@testable import CrabRuneCEF

final class ProbeDownloadStoreTests: XCTestCase {
    private var temporaryDirectory: URL!
    private var downloadsRoot: URL!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("probe-download-store-\(UUID().uuidString)", isDirectory: true)
        downloadsRoot = temporaryDirectory.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
    }

    func testRejectsNonFileRoot() {
        XCTAssertThrowsError(try ProbeDownloadStore(root: URL(string: "https://example.test/downloads")!)) {
            XCTAssertEqual($0 as? ProbeDownloadStoreError, .rootMustBeFileURL)
        }
    }

    func testDestinationsStayContainedAndNamesAreSafe() throws {
        let store = try ProbeDownloadStore(root: downloadsRoot)
        let expected: [(String, String)] = [
            ("../../private/report.pdf", "report.pdf"),
            (#"C:\Users\Alice\..\payload.txt"#, "payload.txt"),
            ("bad\u{0000}name\u{0001}.bin", "badname.bin"),
            ("", "download.bin"),
            (".", "download.bin"),
            ("..", "download.bin"),
            ("🦀", "download.bin"),
            (String(repeating: "a", count: 130), String(repeating: "a", count: 120)),
        ]

        for (index, pair) in expected.enumerated() {
            let destination = try store.destination(
                browserID: 1,
                downloadID: UInt32(index),
                suggestedName: pair.0
            )
            XCTAssertEqual(destination.lastPathComponent, pair.1)
            XCTAssertEqual(destination.deletingLastPathComponent(), destination.deletingLastPathComponent().standardizedFileURL)
            XCTAssertTrue(destination.path.hasPrefix(downloadsRoot.path + "/"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "Store must not write downloaded data")
        }

        let contents = try FileManager.default.contentsOfDirectory(atPath: temporaryDirectory.path)
        XCTAssertEqual(contents, ["downloads"], "The helper must create no app-owned paths elsewhere")
        XCTAssertEqual(try permissions(downloadsRoot), 0o700)
        let sessionDirectory = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: downloadsRoot,
            includingPropertiesForKeys: nil
        ).first)
        XCTAssertEqual(try permissions(sessionDirectory), 0o700)
    }

    func testDuplicateCallbacksReturnStableURLAndLookupFindsIt() throws {
        let store = try ProbeDownloadStore(root: downloadsRoot)
        let first = try store.destination(browserID: 17, downloadID: 9, suggestedName: "first.txt")
        let duplicate = try store.destination(browserID: 17, downloadID: 9, suggestedName: "changed.txt")

        XCTAssertEqual(first, duplicate)
        XCTAssertEqual(first.lastPathComponent, "first.txt")
        XCTAssertEqual(store.lookup(browserID: 17, downloadID: 9), first)
        XCTAssertNil(store.lookup(browserID: 17, downloadID: 10))
    }

    func testBrowserIDsAndStoreRestartsGetIndependentDirectories() throws {
        let firstStore = try ProbeDownloadStore(root: downloadsRoot)
        let first = try firstStore.destination(browserID: 1, downloadID: 3, suggestedName: "same.bin")
        let otherBrowser = try firstStore.destination(browserID: 2, downloadID: 3, suggestedName: "same.bin")
        let otherDownload = try firstStore.destination(browserID: 1, downloadID: 4, suggestedName: "same.bin")
        XCTAssertNotEqual(first, otherBrowser)
        XCTAssertNotEqual(first, otherDownload)
        XCTAssertNotEqual(otherBrowser, otherDownload)

        let restartedStore = try ProbeDownloadStore(root: downloadsRoot)
        XCTAssertNil(restartedStore.lookup(browserID: 1, downloadID: 3))
        let afterRestart = try restartedStore.destination(browserID: 1, downloadID: 3, suggestedName: "same.bin")
        XCTAssertNotEqual(first, afterRestart)
        XCTAssertEqual(first.lastPathComponent, afterRestart.lastPathComponent)
        XCTAssertEqual(try permissions(downloadsRoot), 0o700)

        let sessionDirectories = try FileManager.default.contentsOfDirectory(
            at: downloadsRoot,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(sessionDirectories.count, 2)
        XCTAssertTrue(sessionDirectories.allSatisfy { (try? permissions($0)) == 0o700 })
        let downloadDirectories = try sessionDirectories.flatMap {
            try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
        }
        XCTAssertEqual(downloadDirectories.count, 4)
        XCTAssertTrue(downloadDirectories.allSatisfy { (try? permissions($0)) == 0o700 })
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? Int)
    }
}
