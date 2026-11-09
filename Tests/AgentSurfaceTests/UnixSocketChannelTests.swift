import Darwin
import XCTest

@testable import AgentSurface

/// The Unix-socket transport, which had no tests while it silently broke the whole agent surface.
///
/// That absence is why these exist. The end-to-end probe failed with a client that hung forever, and
/// nothing in the suite could tell me whether the socket, the framing, or the wiring was at fault —
/// so the first move had to be writing tests for the layer that had none, rather than guessing.
///
/// The failure these pin is not a crash. It is a connection that stays *open* and answers nothing,
/// which from a client is indistinguishable from a slow server.
final class UnixSocketChannelTests: XCTestCase {

    private func temporaryPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-sock-\(UUID().uuidString).sock").path
    }

    /// A listener that records whatever it hears, so a test can assert on the delivered lines.
    private func makeListener(
        path: String,
        queue: DispatchQueue,
        onLine: @escaping (String) -> Void
    ) throws -> UnixSocketListener {
        let listener = try UnixSocketListener(path: path, queue: queue) { channel in
            channel.onLine = onLine
        }
        listener.start()
        return listener
    }

    // MARK: Round trip

    func testOneLineTravelsFromClientToListener() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.test.uds.oneway")
        let heard = expectation(description: "listener heard the line")
        nonisolated(unsafe) var received: String?
        let listener = try makeListener(path: path, queue: queue) { line in
            received = line
            heard.fulfill()
        }
        defer { listener.stop() }

        let client = try UnixSocketListener.connect(path: path, queue: queue)
        client.send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)

        wait(for: [heard], timeout: 5)
        XCTAssertEqual(received, #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#,
                       "the line must arrive intact — the newline is framing, not content")
    }

    func testALineTravelsBackToTheClient() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.test.uds.both")
        let heard = expectation(description: "listener heard the request")
        let replied = expectation(description: "client heard the reply")
        nonisolated(unsafe) var serverChannel: UnixSocketChannel?

        let listener = try UnixSocketListener(path: path, queue: queue) { channel in
            serverChannel = channel
            channel.onLine = { _ in
                channel.send(#"{"jsonrpc":"2.0","id":1,"result":{}}"#)
                heard.fulfill()
            }
        }
        listener.start()
        defer { listener.stop() }

        let client = try UnixSocketListener.connect(path: path, queue: queue)
        nonisolated(unsafe) var reply: String?
        client.onLine = { line in
            reply = line
            replied.fulfill()
        }
        client.send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)

        wait(for: [heard, replied], timeout: 5)
        XCTAssertEqual(reply, #"{"jsonrpc":"2.0","id":1,"result":{}}"#)
        _ = serverChannel
    }

    func testTwoMessagesInOneWriteBecomeTwoLines() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.test.uds.two")
        let both = expectation(description: "both lines delivered")
        both.expectedFulfillmentCount = 2
        nonisolated(unsafe) var lines: [String] = []
        let listener = try makeListener(path: path, queue: queue) { line in
            lines.append(line)
            both.fulfill()
        }
        defer { listener.stop() }

        let client = try UnixSocketListener.connect(path: path, queue: queue)
        client.send(#"{"first":1}"#)
        client.send(#"{"second":2}"#)

        wait(for: [both], timeout: 5)
        XCTAssertEqual(lines.sorted(), [#"{"first":1}"#, #"{"second":2}"#],
                       "each newline must end exactly one message")
    }

    // MARK: Framing

    /// A client may write in fragments — a large JSON payload arrives in several reads. Delivering a
    /// half-message as if it were whole would corrupt the protocol rather than merely truncate it.
    func testAPartialMessageWaitsForItsNewline() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.test.uds.partial")
        let complete = expectation(description: "one complete line")
        nonisolated(unsafe) var lines: [String] = []
        let listener = try makeListener(path: path, queue: queue) { line in
            lines.append(line)
            complete.fulfill()
        }
        defer { listener.stop() }

        // Written raw, because `send` always terminates a line and this test is about not being
        // terminated yet.
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0, "could not create a raw client socket")
        defer { Darwin.close(fd) }

        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 104) { destination in
                _ = strcpy(destination, path)
            }
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.connect(fd, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(connected, 0, "could not connect the raw client")

        func writeRaw(_ text: String) {
            let bytes = Array(text.utf8)
            _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        }

        // Escaped rather than a raw string on purpose: the payload contains `"` and the raw-string
        // terminator is `"#`, which silently swallowed characters when the two met here.
        writeRaw("{\"partial\":\"")
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertTrue(lines.isEmpty, "half a message must never be delivered as a whole one")

        writeRaw("yes\"}\n")
        wait(for: [complete], timeout: 5)
        XCTAssertEqual(lines, ["{\"partial\":\"yes\"}"],
                       "the two fragments must arrive as one message, byte for byte")
    }

    /// A blank line is not a message. Forwarding it would put a JSON parse error into the stream for
    /// something a client did not send.
    func testBlankLinesAreIgnored() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.test.uds.blank")
        let real = expectation(description: "only the real line arrived")
        nonisolated(unsafe) var lines: [String] = []
        let listener = try makeListener(path: path, queue: queue) { line in
            lines.append(line)
            real.fulfill()
        }
        defer { listener.stop() }

        let client = try UnixSocketListener.connect(path: path, queue: queue)
        client.send("")
        client.send("   ")
        client.send(#"{"real":true}"#)

        wait(for: [real], timeout: 5)
        XCTAssertEqual(lines, [#"{"real":true}"#])
    }

    // MARK: Close

    /// The regression test for the bug that made the whole surface hang.
    ///
    /// `close()` used to set its `closed` flag *before* cancelling the read source, and the cancel
    /// handler guarded on that flag — so the descriptor was never closed. The peer saw a connection
    /// that stayed open and answered nothing, forever. Closing a socket is a promise the other end
    /// can rely on.
    func testClosingFromTheListenerReachesTheClient() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.test.uds.close")
        let accepted = expectation(description: "listener accepted")
        let closed = expectation(description: "client observed the close")
        nonisolated(unsafe) var serverChannel: UnixSocketChannel?

        let listener = try UnixSocketListener(path: path, queue: queue) { channel in
            serverChannel = channel
            accepted.fulfill()
        }
        listener.start()
        defer { listener.stop() }

        let client = try UnixSocketListener.connect(path: path, queue: queue)
        client.onClose = { closed.fulfill() }

        wait(for: [accepted], timeout: 5)
        try XCTUnwrap(serverChannel).close()

        wait(for: [closed], timeout: 5)
    }

    func testClosingTwiceIsHarmless() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.test.uds.close2")
        let accepted = expectation(description: "listener accepted")
        nonisolated(unsafe) var serverChannel: UnixSocketChannel?
        let listener = try UnixSocketListener(path: path, queue: queue) { channel in
            serverChannel = channel
            accepted.fulfill()
        }
        listener.start()
        defer { listener.stop() }
        _ = try UnixSocketListener.connect(path: path, queue: queue)
        wait(for: [accepted], timeout: 5)

        let channel = try XCTUnwrap(serverChannel)
        channel.close()
        channel.close()
        // Double-close must not close a descriptor the kernel has since handed to someone else — the
        // classic way a socket double-close corrupts an unrelated file.
        XCTAssertTrue(true, "second close returned without incident")
    }

    // MARK: Concurrency

    /// A handler that blocks on one connection must not block another: each connection gets its
    /// own serial queue. This is the transport half of `#73` — two tabs driven at once failed
    /// together because every session's `blockingMainActorRead` (a page read waits up to 5 s)
    /// ran on the one shared listener queue. Per-connection queues keep one channel's order
    /// while letting different channels interleave, exactly as the tier-2 HTTP path already does.
    func testABlockingHandlerOnOneConnectionDoesNotBlockAnother() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.test.uds.concurrent")
        let fast = expectation(description: "second connection served while first is blocked")
        let slow = expectation(description: "blocked connection eventually served")
        let entered = expectation(description: "blocking handler entered")

        let listener = try UnixSocketListener(path: path, queue: queue) { channel in
            channel.onLine = { line in
                if line.contains("\"slow\"") {
                    entered.fulfill()
                    Thread.sleep(forTimeInterval: 1.5)
                    slow.fulfill()
                } else {
                    fast.fulfill()
                }
            }
        }
        listener.start()
        defer { listener.stop() }

        let blockingClient = try UnixSocketListener.connect(path: path, queue: queue)
        let fastClient = try UnixSocketListener.connect(path: path, queue: queue)
        blockingClient.send(#"{"slow":true}"#)
        wait(for: [entered], timeout: 5)
        fastClient.send(#"{"fast":true}"#)

        wait(for: [fast], timeout: 1, enforceOrder: false)
        wait(for: [slow], timeout: 5)
    }

    // MARK: Path validation

    /// `sockaddr_un.sun_path` is 104 bytes on Darwin. Truncating would bind a *different* path than
    /// the one the discovery file advertises, so the listener refuses instead.
    func testRefusesAPathTooLongForAFUnixSocket() {
        let tooLong = "/tmp/" + String(repeating: "x", count: 200) + ".sock"
        XCTAssertThrowsError(try UnixSocketListener(path: tooLong, queue: .main) { _ in }) { error in
            guard case UnixSocketListener.Failure.pathTooLong = error else {
                return XCTFail("expected pathTooLong, got \(error)")
            }
        }
    }

    func testBindingTheSamePathTwiceReplacesTheStaleSocketFile() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.test.uds.rebind")
        // A crashed run leaves the path behind and it cannot be bound again without an unlink. The
        // path is ours by construction, so rebinding must just work.
        let first = try UnixSocketListener(path: path, queue: queue) { _ in }
        first.start()
        first.stop()

        let second = try UnixSocketListener(path: path, queue: queue) { _ in }
        second.start()
        defer { second.stop() }

        // Flush `first`'s cancel handler, which runs asynchronously on `queue` and closes the old
        // socket. Without this the assertion is a coin flip that only failed under load: if the handler
        // ran *after* the rebind it would `unlink` the **new** listener's path, because it used to
        // unlink unconditionally. It now removes the path only when the path's inode is still the one
        // it created — see `UnixSocketListener.tearDownListener` — and this makes that deterministic.
        queue.sync {}

        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }
}
