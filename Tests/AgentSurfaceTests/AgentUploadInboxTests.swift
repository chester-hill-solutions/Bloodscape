import Foundation
import XCTest

@testable import AgentSurface

/// The person's upload inbox: a name, never a path, and a folder the agent cannot leave.
final class AgentUploadInboxTests: XCTestCase {
    private var support: URL!

    override func setUpWithError() throws {
        support = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-upload-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: support)
    }

    private func write(_ name: String, _ text: String = "hello") throws -> URL {
        let root = AgentUploadInbox.root(support: support)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testReadsAPlainFileAndInfersItsMimeType() throws {
        _ = try write("note.txt", "hello")
        let file = try AgentUploadInbox.read(name: "note.txt", support: support)
        XCTAssertEqual(file.name, "note.txt")
        XCTAssertEqual(file.data, Data("hello".utf8))
        XCTAssertEqual(file.mimeType, "text/plain")
    }

    func testAnUnknownExtensionIsOctetStream() throws {
        _ = try write("blob.zzz", "bytes")
        XCTAssertEqual(
            try AgentUploadInbox.read(name: "blob.zzz", support: support).mimeType,
            "application/octet-stream"
        )
    }

    func testTheInboxIsOwnerOnly() throws {
        try AgentUploadInbox.ensure(support: support)
        let attributes = try FileManager.default.attributesOfItem(
            atPath: AgentUploadInbox.root(support: support).path
        )
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(mode & 0o777, 0o700)
    }

    /// A name is not a path. Every spelling that could leave the folder is refused before a URL is
    /// built; the traversal does not have to be clever to be wrong.
    func testPathShapedNamesAreRefused() {
        for name in ["../secret", "a/b", "a\\b", "..", ".hidden", "", String(repeating: "a", count: 256)] {
            XCTAssertThrowsError(try AgentUploadInbox.read(name: name, support: support), name) { error in
                guard case AgentUploadError.refused = error else {
                    // An over-long name is a size refusal, not a traversal; both are honest.
                    if case AgentUploadError.tooLarge = error { return }
                    return XCTFail("\(name): \(error)")
                }
            }
        }
    }

    func testAMissingFileIsNotFound() {
        XCTAssertThrowsError(try AgentUploadInbox.read(name: "absent.txt", support: support)) { error in
            XCTAssertEqual(error as? AgentUploadError, .notFound("absent.txt"))
        }
    }

    func testASymlinkOutOfTheInboxIsRefused() throws {
        let outside = support.appendingPathComponent("outside.txt")
        try Data("secret".utf8).write(to: outside)
        let root = AgentUploadInbox.root(support: support)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link.txt"), withDestinationURL: outside
        )
        XCTAssertThrowsError(try AgentUploadInbox.read(name: "link.txt", support: support)) { error in
            guard case AgentUploadError.refused = error else {
                return XCTFail("a symlink out of the inbox must be refused, got \(error)")
            }
        }
    }

    func testADirectoryIsNotAFile() throws {
        let root = AgentUploadInbox.root(support: support)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("folder"), withIntermediateDirectories: true
        )
        XCTAssertThrowsError(try AgentUploadInbox.read(name: "folder", support: support)) { error in
            guard case AgentUploadError.refused = error else {
                return XCTFail("a directory must not be read as a file, got \(error)")
            }
        }
    }

    func testTheSizeCapIsEnforced() throws {
        let big = AgentUploadInbox.root(support: support).appendingPathComponent("big.bin")
        try FileManager.default.createDirectory(
            at: AgentUploadInbox.root(support: support), withIntermediateDirectories: true
        )
        try Data(count: AgentUploadInbox.maximumBytes + 1).write(to: big)
        XCTAssertThrowsError(try AgentUploadInbox.read(name: "big.bin", support: support)) { error in
            XCTAssertEqual(error as? AgentUploadError, .tooLarge(AgentUploadInbox.maximumBytes))
        }
    }
}
