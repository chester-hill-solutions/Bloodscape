import Darwin
import Foundation
import XCTest

@testable import CrabCLIKit

/// The repl's input contract, which exists because a day-old repl held the browser's single client
/// slot. The two failures are "input can never arrive" and "input stopped arriving"; both must end
/// the session rather than leave the socket held.
final class ReplInputTests: XCTestCase {

    private func pipePair() -> (read: Int32, write: Int32) {
        var descriptors = [Int32](repeating: 0, count: 2)
        XCTAssertEqual(pipe(&descriptors), 0)
        return (descriptors[0], descriptors[1])
    }

    func testReadsLinesAndTreatsEOFAsEOF() {
        let descriptors = pipePair()
        defer {
            Darwin.close(descriptors.read)
            Darwin.close(descriptors.write)
        }
        let input = Array("one\ntwo\n".utf8)
        _ = input.withUnsafeBytes { Darwin.write(descriptors.write, $0.baseAddress, $0.count) }
        Darwin.close(descriptors.write)

        var reader = ReplInputReader()
        XCTAssertEqual(reader.nextLine(fd: descriptors.read, timeout: 1), .line("one"))
        XCTAssertEqual(reader.nextLine(fd: descriptors.read, timeout: 1), .line("two"))
        XCTAssertEqual(reader.nextLine(fd: descriptors.read, timeout: 1), .eof)
    }

    /// A partial final line is still a line: EOF terminates it, exactly as a terminal would.
    func testAPartialFinalLineIsDeliveredAtEOF() {
        let descriptors = pipePair()
        defer { Darwin.close(descriptors.read) }
        let input = Array("unterminated".utf8)
        _ = input.withUnsafeBytes { Darwin.write(descriptors.write, $0.baseAddress, $0.count) }
        Darwin.close(descriptors.write)

        var reader = ReplInputReader()
        XCTAssertEqual(reader.nextLine(fd: descriptors.read, timeout: 1), .line("unterminated"))
        XCTAssertEqual(reader.nextLine(fd: descriptors.read, timeout: 1), .eof)
    }

    /// The lease: no input for the budget ends the read. The writer stays open, so this is idle, not
    /// EOF — the distinction the repl needs to say why it closed.
    func testAnIdleDescriptorTimesOut() {
        let descriptors = pipePair()
        defer {
            Darwin.close(descriptors.read)
            Darwin.close(descriptors.write)
        }
        var reader = ReplInputReader()
        XCTAssertEqual(reader.nextLine(fd: descriptors.read, timeout: 0.1), .idleTimeout)
    }

    /// A FIFO with no writer can never produce a line. It is refused before connecting, so the
    /// browser's single slot is not taken by a session nobody can type into.
    func testAFIFOWithNoWriterIsRefused() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-fifo-\(UUID().uuidString)").path
        XCTAssertEqual(mkfifo(path, 0o600), 0)
        defer { unlink(path) }

        let fd = open(path, O_RDONLY | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }

        // Model the stale session: a writer existed and went away. macOS reports that as readable at
        // EOF, not as POLLHUP, so the helper must probe rather than trust the poll flags.
        let writer = open(path, O_WRONLY | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(writer, 0)
        Darwin.close(writer)

        let reason = try XCTUnwrap(ReplInput.refuseReason(fd: fd))
        XCTAssertTrue(reason.contains("FIFO with no writer"), reason)
        XCTAssertTrue(reason.contains("crab exec"), reason)
    }

    /// A terminal is not a FIFO, and a pipe with a live writer is a legitimate session. Refusing
    /// either would be a repair that breaks the normal case.
    func testAPipeWithAWriterIsNotRefused() {
        let descriptors = pipePair()
        defer {
            Darwin.close(descriptors.read)
            Darwin.close(descriptors.write)
        }
        XCTAssertNil(ReplInput.refuseReason(fd: descriptors.read))
    }
}
