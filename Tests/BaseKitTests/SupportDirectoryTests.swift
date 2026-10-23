import Foundation
import XCTest

@testable import BaseKit

/// The environment opt-in that relocates the support directory for one launch (`CRAB_SUPPORT_DIR`).
///
/// **These tests must never touch `~/Library/Application Support/crab-browser`.** That directory is
/// Chromium's whole user-data directory — cookies, logins — not just this app's JSON, and a test
/// that created it would be the exact accident this slice exists to prevent. So every case runs
/// against a fabricated `realDirectory`, and the only directories actually created live under the
/// temporary directory.
final class SupportDirectoryTests: XCTestCase {

    /// "/Users/nobody/…" does not exist and is never created; it only has to *look* like a real
    /// support directory so the fallback is unambiguous in an assertion.
    private let real = URL(
        fileURLWithPath: "/Users/nobody/Library/Application Support/crab-browser",
        isDirectory: true
    )

    private var scratchPaths: [URL] = []

    override func tearDown() {
        for path in scratchPaths { try? FileManager.default.removeItem(at: path) }
        scratchPaths = []
        super.tearDown()
    }

    /// A path we intend the resolver to create, tracked so `tearDown` removes it.
    private func makeScratchPath() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-support-\(UUID().uuidString)", isDirectory: true)
        scratchPaths.append(url)
        return url
    }

    /// `nil` is an absent variable; any string is a present one.
    private func resolve(
        _ value: String?,
        warn: (String) -> Void = { _ in }
    ) -> SupportDirectory.Resolution {
        let environment = value.map { [SupportDirectory.variable: $0] } ?? [:]
        return SupportDirectory.resolve(environment: environment, realDirectory: real, warn: warn)
    }

    // MARK: The default

    /// Unset is the product path and must be **silent**: nothing was asked for, so there is nothing
    /// to refuse.
    func testNothingAskedForUsesTheRealDirectory() {
        var warnings: [String] = []
        let resolution = resolve(nil) { warnings.append($0) }
        XCTAssertFalse(resolution.isScratch)
        XCTAssertEqual(resolution.directory.path, real.path)
        XCTAssertTrue(warnings.isEmpty, "the default is not a refusal and must not print one")
    }

    func testAnAbsolutePathIsUsedAndTheDirectoryIsCreated() {
        let scratch = makeScratchPath()
        var warnings: [String] = []
        let resolution = resolve("  \(scratch.path)  ") { warnings.append($0) }
        XCTAssertTrue(resolution.isScratch, "an absolute path is exactly what the opt-in is for")
        XCTAssertEqual(resolution.directory.path, scratch.path)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: scratch.path),
            "the point of a scratch launch is a directory that exists and is a throwaway"
        )
        XCTAssertTrue(warnings.isEmpty)
    }

    // MARK: Fail closed, and say so

    /// Present-but-blank is a refusal rather than "unset": `CRAB_SUPPORT_DIR= app` looks like it
    /// pointed somewhere, and the trace is what stops that belief surviving the launch.
    func testAnEmptyValueIsRefusedLoudly() {
        for value in ["", "   ", "\n"] {
            var warnings: [String] = []
            let resolution = resolve(value) { warnings.append($0) }
            XCTAssertFalse(resolution.isScratch)
            XCTAssertEqual(resolution.directory.path, real.path)
            XCTAssertEqual(warnings.count, 1, "'\(value)' must not silently look like a scratch launch")
        }
    }

    /// A relative path resolves against the *process's* working directory — for a bundled app that
    /// is `/`, not the shell that launched it — so it is refused rather than guessed.
    func testARelativePathIsRefusedLoudly() {
        for value in ["scratch", "./scratch", "../scratch", "~/crab", "Library/Application Support/crab-browser"] {
            var warnings: [String] = []
            let resolution = resolve(value) { warnings.append($0) }
            XCTAssertFalse(resolution.isScratch, "'\(value)' is not something the app can resolve")
            XCTAssertEqual(resolution.directory.path, real.path)
            XCTAssertEqual(warnings.count, 1)
        }
    }

    /// The uncreatable case, driven for real: a *file* stands where an intermediate directory
    /// would need to be, so `createDirectory` fails and the resolver must fall back loudly.
    func testAPathThatCannotBeCreatedIsRefusedLoudly() throws {
        let blocker = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-support-blocker-\(UUID().uuidString)")
        try Data("not a directory".utf8).write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }

        let unusable = blocker.appendingPathComponent("child")
        var warnings: [String] = []
        let resolution = resolve(unusable.path) { warnings.append($0) }
        XCTAssertFalse(resolution.isScratch)
        XCTAssertEqual(resolution.directory.path, real.path)
        XCTAssertEqual(
            warnings.count, 1,
            "a refusal nobody sees is how a destructive check runs against the real workspace"
        )
        XCTAssertTrue(warnings[0].contains(unusable.path), "the line must name the path that failed")
    }

    /// A value that *is* the original is refused even though it is a perfectly good absolute path:
    /// otherwise a "scratch" launch would run a destructive check against the real workspace while
    /// looking correct.
    func testNamingTheRealDirectoryIsRefusedLoudly() {
        var warnings: [String] = []
        let resolution = resolve(real.path) { warnings.append($0) }
        XCTAssertFalse(resolution.isScratch)
        XCTAssertEqual(resolution.directory.path, real.path)
        XCTAssertEqual(warnings.count, 1)
    }
}
