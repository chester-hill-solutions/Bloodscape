import Darwin
import Foundation
import XCTest

@testable import CrabCLIKit

/// The CLI's stderr writer. These tests pin a crash, not a formatting rule: `crab` died with
/// `Abort trap: 6` when a refusal message was written through the raising `FileHandle` API to a
/// descriptor whose pty had gone (`FIELD-NOTES-14.md` §3). A test that reaches its assertions at all
/// is the assertion that the writer did not raise.
final class CLIStderrTests: XCTestCase {

    private func pipePair() -> (read: Int32, write: Int32) {
        var descriptors = [Int32](repeating: 0, count: 2)
        XCTAssertEqual(pipe(&descriptors), 0)
        return (descriptors[0], descriptors[1])
    }

    /// A descriptor that is already closed is what `FileHandle.standardError.write` raised on. The
    /// writer must swallow it and report failure, and the process must still be here afterwards.
    func testAClosedDescriptorIsIgnoredAndDoesNotRaise() {
        let dead = open("/dev/null", O_WRONLY)
        XCTAssertGreaterThanOrEqual(dead, 0)
        Darwin.close(dead)

        XCTAssertFalse(CLIStderr.write("crab: the writer slot is full\n", fd: dead))

        // If the writer had raised, this line would never run: the whole test binary would abort.
        let live = pipePair()
        defer {
            Darwin.close(live.read)
            Darwin.close(live.write)
        }
        XCTAssertTrue(CLIStderr.write("crab: still here\n", fd: live.write))
    }

    /// The same failure one layer below the exception: a pipe whose reader has exited. Without
    /// `SIGPIPE` ignored the kernel kills the process before `write` can return `EPIPE`, so this pins
    /// the signal half of "a message must never end the CLI".
    func testAPipeWithNoReaderDoesNotKillTheProcess() {
        let descriptors = pipePair()
        Darwin.close(descriptors.read)
        defer { Darwin.close(descriptors.write) }

        XCTAssertFalse(CLIStderr.write("crab: nobody is reading\n", fd: descriptors.write))

        // Still alive, and a live descriptor still works.
        let live = pipePair()
        defer {
            Darwin.close(live.read)
            Darwin.close(live.write)
        }
        XCTAssertTrue(CLIStderr.write("crab: still here\n", fd: live.write))
    }

    /// A live pipe receives exactly the bytes given — no newline added, nothing dropped. The repl's
    /// prompt is written without one, and `fail` supplies its own.
    func testTheMessageIsWrittenVerbatim() {
        let descriptors = pipePair()
        defer {
            Darwin.close(descriptors.read)
            Darwin.close(descriptors.write)
        }

        XCTAssertTrue(CLIStderr.write("crab: one\ntwo\n", fd: descriptors.write))

        var buffer = [UInt8](repeating: 0, count: 64)
        let count = Darwin.read(descriptors.read, &buffer, buffer.count)
        XCTAssertGreaterThan(count, 0)
        XCTAssertEqual(String(decoding: buffer[0..<count], as: UTF8.self), "crab: one\ntwo\n")
    }

    /// An empty message is a no-op rather than a zero-byte `write` — a short write of nothing would
    /// otherwise be indistinguishable from a failure. The write end is closed before the read so the
    /// assertion is "no bytes were produced", not "read blocks waiting for bytes that will not come".
    func testAnEmptyMessageWritesNothing() {
        let descriptors = pipePair()
        XCTAssertTrue(CLIStderr.write("", fd: descriptors.write))
        Darwin.close(descriptors.write)
        defer { Darwin.close(descriptors.read) }
        var buffer = [UInt8](repeating: 0, count: 8)
        XCTAssertEqual(Darwin.read(descriptors.read, &buffer, buffer.count), 0)
    }
}
