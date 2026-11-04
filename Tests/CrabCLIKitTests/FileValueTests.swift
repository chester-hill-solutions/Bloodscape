import Foundation
import XCTest

@testable import CrabCLIKit

/// `@file:` values exist because a terminal cuts a line at roughly 4 kB and the cut is silent, and
/// because a line cannot carry a newline (FIELD-NOTES-13 §3). These tests pin the two halves that
/// make the feature safe: what the value becomes, and that every way of getting it wrong is said
/// aloud rather than delivered as half a value.
final class FileValueTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("file-value-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Writes `data` to a fresh file and returns its path.
    private func file(named name: String, data: Data) throws -> String {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url.path
    }

    private func file(named name: String, text: String) throws -> String {
        try file(named: name, data: Data(text.utf8))
    }

    private func reference(_ path: String, key: String = "value") -> [String: String] {
        [key: "@file:" + path]
    }

    // MARK: Reading

    func testReadsTheFileAsTheValue() throws {
        let path = try file(named: "model.json", text: #"{"mode":"plain"}"#)
        XCTAssertEqual(
            FileValue.resolve(reference(path)),
            .success(["value": #"{"mode":"plain"}"#])
        )
    }

    /// An editor writes a final newline as file structure, not content. Exactly one is removed, so
    /// a value that genuinely ends in a newline is still deliverable (`text\n\n` → `text\n`) and a
    /// file without one is taken verbatim.
    func testRemovesExactlyOneTrailingLineEnding() throws {
        let lf = try file(named: "lf.txt", text: "text\n")
        XCTAssertEqual(FileValue.resolve(reference(lf)), .success(["value": "text"]))

        let crlf = try file(named: "crlf.txt", text: "text\r\n")
        XCTAssertEqual(FileValue.resolve(reference(crlf)), .success(["value": "text"]))

        let two = try file(named: "two.txt", text: "text\n\n")
        XCTAssertEqual(
            FileValue.resolve(reference(two)),
            .success(["value": "text\n"]),
            "one line ending is structure; the second is content"
        )

        let bare = try file(named: "bare.txt", text: "text")
        XCTAssertEqual(FileValue.resolve(reference(bare)), .success(["value": "text"]))

        let cr = try file(named: "cr.txt", text: "text\r")
        XCTAssertEqual(
            FileValue.resolve(reference(cr)),
            .success(["value": "text\r"]),
            "a lone carriage return is content, not a line ending"
        )
    }

    func testMultiLineContentSurvivesWhole() throws {
        let path = try file(named: "body.txt", text: "first\n\nthird\n")
        XCTAssertEqual(
            FileValue.resolve(reference(path)),
            .success(["value": "first\n\nthird"])
        )
    }

    // MARK: Refusals — four facts, never a silent empty value

    func testMissingFileNamesTheArgumentAndPath() {
        let path = directory.appendingPathComponent("not-there.txt").path
        XCTAssertEqual(
            FileValue.resolve(reference(path)),
            .failure(.fileMissing(key: "value", path: path))
        )
    }

    func testPathlessReferenceIsMissing() {
        XCTAssertEqual(
            FileValue.resolve(["value": "@file:"]),
            .failure(.fileMissing(key: "value", path: ""))
        )
    }

    func testDirectoryIsUnreadableRatherThanRead() throws {
        let path = directory.appendingPathComponent("a-directory", isDirectory: true).path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        XCTAssertEqual(
            FileValue.resolve(reference(path)),
            .failure(.fileUnreadable(key: "value", path: path))
        )
    }

    func testEmptyFileIsAnErrorNotAnEmptyValue() throws {
        let path = try file(named: "empty.txt", text: "")
        XCTAssertEqual(
            FileValue.resolve(reference(path)),
            .failure(.fileEmpty(key: "value", path: path)),
            "an empty value is spelled value=\"\"; an empty file is a mistake"
        )
    }

    func testNonUTF8FileIsNotText() throws {
        let path = try file(named: "binary.bin", data: Data([0xFF, 0xFE, 0xFA]))
        XCTAssertEqual(
            FileValue.resolve(reference(path)),
            .failure(.fileNotText(key: "value", path: path))
        )
    }

    // MARK: Shape

    func testArgumentsWithoutReferencesAreReturnedUnchanged() {
        let arguments = ["selector": "#editor", "value": "plain"]
        XCTAssertEqual(FileValue.resolve(arguments), .success(arguments))
    }

    func testPrefixMustStartTheValue() throws {
        let path = try file(named: "model.json", text: "content")
        XCTAssertEqual(
            FileValue.resolve(["value": "prefix @file:" + path]),
            .success(["value": "prefix @file:" + path]),
            "a reference in the middle of a value is data"
        )
        XCTAssertEqual(
            FileValue.resolve(["value": " @file:" + path]),
            .success(["value": " @file:" + path]),
            "a leading space means the value does not start with the prefix"
        )
    }

    /// One level of reference, always: a file whose content names another file is content. Anything
    /// else would make reading a file have side effects the caller did not write.
    func testFileContentIsNotRescannedForThePrefix() throws {
        let path = try file(named: "nested.txt", text: "@file:/etc/passwd")
        XCTAssertEqual(
            FileValue.resolve(reference(path)),
            .success(["value": "@file:/etc/passwd"])
        )
    }

    /// Dictionary order is arbitrary; a diagnostic that changes between runs cannot be trusted, so
    /// the first broken key in sorted order is the one reported.
    func testBrokenReferencesReportTheSortedFirstKey() {
        let missing = directory.appendingPathComponent("nope.txt").path
        let arguments = ["zeta": "@file:" + missing, "alpha": "@file:" + missing]
        XCTAssertEqual(
            FileValue.resolve(arguments),
            .failure(.fileMissing(key: "alpha", path: missing))
        )
    }

    func testTheValueIsOnlyResolvedForTheNamedKey() throws {
        let path = try file(named: "model.json", text: "content")
        let resolved = try FileValue.resolve(["a": "@file:" + path, "b": "plain"]).get()
        XCTAssertEqual(resolved["a"], "content")
        XCTAssertEqual(resolved["b"], "plain")
    }
}
