import Darwin
import Foundation
import XCTest

@testable import CrabCLIKit

/// The repl's stdout writer. These tests pin a stall, not a formatting rule: a piped `crab repl` held
/// every result in a block-buffered stdout until the process exited, so a caller driving it through a
/// pipe waited forever (`FIELD-NOTES-13.md` §2).
///
/// The stream is deliberately **not** closed before the read. Closing flushes, which is precisely the
/// behaviour that made the bug invisible in a one-shot verb — a test that closed first would pass with
/// or without the flush and prove nothing.
final class CLIStdoutTests: XCTestCase {

    private func bufferedPipe() throws -> (read: Int32, stream: UnsafeMutablePointer<FILE>) {
        var descriptors = [Int32](repeating: -1, count: 2)
        guard pipe(&descriptors) == 0 else {
            throw XCTSkip("pipe() failed (\(String(cString: strerror(errno)))): descriptor table exhausted")
        }
        guard descriptors[0] > STDERR_FILENO, descriptors[1] > STDERR_FILENO else {
            Darwin.close(descriptors[0])
            Darwin.close(descriptors[1])
            throw XCTSkip("pipe() returned a standard descriptor: runner stdio is closed")
        }
        guard let stream = fdopen(descriptors[1], "w") else {
            Darwin.close(descriptors[0])
            Darwin.close(descriptors[1])
            throw XCTSkip("fdopen failed")
        }
        // Block buffered, exactly like a stdout that is not a terminal.
        XCTAssertEqual(setvbuf(stream, nil, _IOFBF, 0), 0)
        return (descriptors[0], stream)
    }

    /// Is anything readable within `milliseconds`? A poll rather than a read, because a blocking read
    /// on a stream nobody flushed is a hang — and a hanging test costs the whole gate's budget.
    private func isReadable(_ descriptor: Int32, within milliseconds: Int32) -> Bool {
        var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return poll(&entry, 1, milliseconds) == 1
    }

    /// The fix, pinned: a line written through the helper reaches the pipe immediately, while the
    /// stream is still open.
    func testALineIsReadableBeforeTheStreamCloses() throws {
        let (descriptor, stream) = try bufferedPipe()
        defer {
            fclose(stream)
            Darwin.close(descriptor)
        }

        CLIStdout.writeLine("hello", to: stream)

        XCTAssertTrue(
            isReadable(descriptor, within: 2_000),
            "the line is still sitting in the buffer: a piped repl would leave the caller waiting"
        )

        var buffer = [UInt8](repeating: 0, count: 32)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        XCTAssertEqual(count, 6)
        XCTAssertEqual(String(decoding: buffer[0..<count], as: UTF8.self), "hello\n")
    }

    /// The control: the same block-buffered stream, written directly, holds the bytes back. Without
    /// this, the test above could be passing because the buffer happened to flush for another reason,
    /// and it would keep passing after the flush was removed.
    func testABlockBufferedStreamWithoutTheFlushHoldsTheLineBack() throws {
        let (descriptor, stream) = try bufferedPipe()
        defer {
            fclose(stream)
            Darwin.close(descriptor)
        }

        fputs("hello", stream)
        fputc(0x0A, stream)

        XCTAssertFalse(
            isReadable(descriptor, within: 200),
            "the unflushed line was readable: the test above proves nothing on this platform"
        )
    }

    /// A multi-line payload is delivered whole, in order — the repl prints JSON, not single lines.
    func testAMultiLinePayloadArrivesWhole() throws {
        let (descriptor, stream) = try bufferedPipe()
        defer {
            fclose(stream)
            Darwin.close(descriptor)
        }

        CLIStdout.writeLine("{\n  \"a\": 1\n}", to: stream)

        XCTAssertTrue(isReadable(descriptor, within: 2_000))
        var buffer = [UInt8](repeating: 0, count: 64)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        XCTAssertEqual(String(decoding: buffer[0..<count], as: UTF8.self), "{\n  \"a\": 1\n}\n")
    }
}
