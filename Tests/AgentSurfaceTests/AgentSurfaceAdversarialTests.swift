import Darwin
import XCTest

@testable import AgentSurface

/// Adversarial transport tests — the failure modes the happy path never visits.
///
/// Written by the independent verifier for M4. The existing `UnixSocketChannelTests` prove the
/// transport works; this file tries to break it, because the shipped guarantees that matter under
/// attack are *bounds*: a maximum message size, back-pressure on a peer that stops reading, and a
/// connection that dies mid-message. None of those were covered, and an unbounded read buffer or an
/// unbounded write retry is a denial-of-service that looks like nothing at all in a log.
///
/// Every test here drives the real `UnixSocketChannel`/`UnixSocketListener` over real file
/// descriptors. Nothing is mocked, because the bugs this file is looking for live in the syscall
/// boundary that a mock would replace with a friendly one.
final class AgentSurfaceAdversarialTests: XCTestCase {

    /// `UnixSocketChannel.maxBufferedBytes` is 4 MiB and private. The tests below need to sit just
    /// either side of it; the value is duplicated here so a change to the cap shows up as a failing
    /// test rather than a silently-weaker bound.
    private static let bufferCap = 4 * 1024 * 1024

    private func temporaryPath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("adv-\(UUID().uuidString).sock").path
    }

    // MARK: Raw helpers

    /// A raw connected client, so a test can write bytes with precise framing (or deliberately
    /// without it). `UnixSocketChannel.send` always terminates a line, which is exactly the thing an
    /// oversized-message test must not do.
    private func connectRaw(path: String, nonBlocking: Bool) -> Int32? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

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
        guard connected == 0 else {
            Darwin.close(fd)
            return nil
        }
        if nonBlocking {
            let flags = fcntl(fd, F_GETFL, 0)
            if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        }
        // Writing to a socket whose peer has gone raises SIGPIPE (whose default disposition kills
        // the process) *before* `write` can return EPIPE. A test process is not the app process, and
        // the app relies on someone else having installed SIG_IGN — so a test that writes into a
        // closed peer must opt out explicitly or it dies with signal 13.
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    /// Writes until the bytes are accepted or the peer refuses them. Returns the number of bytes the
    /// kernel accepted. Non-blocking, so an oversized payload whose peer has closed cannot wedge the
    /// test thread — the whole point of the exercise.
    @discardableResult
    private func blastUntilRefused(fd: Int32, total: Int, chunk: Int = 64 * 1024, deadline: TimeInterval = 60) -> Int {
        let bytes = [UInt8](repeating: 0x41, count: chunk)   // 'A'
        var written = 0
        let start = Date()
        while written < total, Date().timeIntervalSince(start) < deadline {
            let n = bytes.withUnsafeBytes { raw in
                Darwin.write(fd, raw.baseAddress, raw.count)
            }
            if n > 0 {
                written += n
                continue
            }
            if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                usleep(2_000)          // the peer has not drained; give it a moment
                continue
            }
            break                       // EPIPE/ECONNRESET — the peer refused or closed
        }
        return written
    }

    private func listener(
        path: String,
        queue: DispatchQueue,
        onConnection: @escaping (UnixSocketChannel) -> Void
    ) throws -> UnixSocketListener {
        let listener = try UnixSocketListener(path: path, queue: queue) { channel in
            onConnection(channel)
        }
        listener.start()
        return listener
    }

    // MARK: Size bound

    /// A payload well over a megabyte must survive the transport. This is the "large payload" case:
    /// it is the boundary just *below* the cap, and it must not be truncated, split, or dropped.
    func testALargeMessageUnderTheCapArrivesIntact() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.adversarial.large")
        let arrived = expectation(description: "the large line arrived whole")
        nonisolated(unsafe) var received: String?

        let sut = try listener(path: path, queue: queue) { channel in
            channel.onLine = { line in
                received = line
                arrived.fulfill()
            }
        }
        defer { sut.stop() }

        let payload = String(repeating: "A", count: 1_200_000)
        let line = #"{"pad":""# + payload + #""}"#
        let client = try UnixSocketListener.connect(path: path, queue: queue)
        client.send(line)

        wait(for: [arrived], timeout: 60)
        XCTAssertEqual(received?.count, line.count, "the whole message must arrive, not a prefix")
        XCTAssertEqual(received, line, "bytes must be identical — framing is not content")
    }

    /// The 4 MiB cap must be *reachable*: a client that streams past it without ever sending a
    /// newline must have its connection closed, not have its bytes buffered until the app dies.
    ///
    /// The assertion is deliberately threefold: the server-side channel closes, no partial line is
    /// ever delivered, and the writer's own kernel writes start failing (EPIPE) because the server
    /// hung up. If only the first held, the client could still be filling a buffer nobody reads.
    func testAnUnterminatedMessageOverTheCapClosesTheConnection() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.adversarial.cap")
        let serverClosed = expectation(description: "server closed the over-cap connection")
        nonisolated(unsafe) var delivered: [String] = []

        let sut = try listener(path: path, queue: queue) { channel in
            channel.onLine = { delivered.append($0) }
            channel.onClose = { serverClosed.fulfill() }
        }
        defer { sut.stop() }

        guard let fd = connectRaw(path: path, nonBlocking: true) else {
            return XCTFail("could not open a raw client connection")
        }
        defer { Darwin.close(fd) }

        // 6 MiB, comfortably past the 4 MiB cap, and with no terminating newline.
        let written = blastUntilRefused(fd: fd, total: 6 * 1024 * 1024)

        wait(for: [serverClosed], timeout: 60)
        XCTAssertLessThan(written, 6 * 1024 * 1024,
                          "the server must refuse the tail instead of buffering all 6 MiB")
        XCTAssertGreaterThanOrEqual(written, Self.bufferCap,
                          "the cap is only reachable if at least a cap's worth was accepted first")
        XCTAssertTrue(delivered.isEmpty,
                      "an unterminated message must never surface as a line")
    }

    /// The same cap applies to a *terminated* message that is simply too big. The check runs before
    /// line emission, so "the 4 MiB cap is on un-terminated messages" is a weaker claim than the
    /// code actually makes — this pins the stronger, real behaviour.
    func testATerminatedMessageOverTheCapIsAlsoRefused() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.adversarial.capterm")
        let serverClosed = expectation(description: "server closed the over-cap terminated message")
        nonisolated(unsafe) var delivered: [String] = []

        let sut = try listener(path: path, queue: queue) { channel in
            channel.onLine = { delivered.append($0) }
            channel.onClose = { serverClosed.fulfill() }
        }
        defer { sut.stop() }

        guard let fd = connectRaw(path: path, nonBlocking: true) else {
            return XCTFail("could not open a raw client connection")
        }
        defer { Darwin.close(fd) }

        // A well-formed JSON message whose body alone exceeds the cap, terminated by a newline.
        let prefix = Array(#"{"jsonrpc":"2.0","id":1,"method":"ping","pad":""#.utf8)
        var written = 0
        written += prefix.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        written = blastUntilRefused(fd: fd, total: 6 * 1024 * 1024 + written)
        _ = [UInt8]("\"}\n".utf8).withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }

        wait(for: [serverClosed], timeout: 60)
        XCTAssertTrue(delivered.isEmpty, "a message over the cap must not be delivered at all")
    }

    // MARK: Load and ordering

    /// Many messages back-to-back in a single burst must all arrive, in order, exactly once. A
    /// transport that coalesces or reorders under load corrupts a protocol silently.
    func testManyRapidMessagesAllArriveInOrder() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.adversarial.burst")
        let count = 500
        let all = expectation(description: "every message arrived")
        all.expectedFulfillmentCount = count
        nonisolated(unsafe) var received: [String] = []

        let sut = try listener(path: path, queue: queue) { channel in
            channel.onLine = { line in
                received.append(line)
                all.fulfill()
            }
        }
        defer { sut.stop() }

        let client = try UnixSocketListener.connect(path: path, queue: queue)
        for i in 0..<count {
            client.send(#"{"n":\#(i)}"#)
        }

        wait(for: [all], timeout: 30)
        XCTAssertEqual(received.count, count, "no message may be lost or merged")
        XCTAssertEqual(received, (0..<count).map { #"{"n":\#($0)}"# }, "order must be preserved")
    }

    // MARK: Liveness

    /// A client that connects and then says nothing must not wedge the listener. The listener is not
    /// responsible for the one-client policy (that lives in `AgentSurfaceHost`), so the property
    /// that matters at this layer is that silence from one connection does not stop another from
    /// being accepted and served.
    func testAClientThatConnectsAndNeverSendsDoesNotBlockOtherConnections() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.adversarial.silent")
        let served = expectation(description: "the second client was served")
        nonisolated(unsafe) var lines: [String] = []
        nonisolated(unsafe) var channels: [UnixSocketChannel] = []

        let sut = try listener(path: path, queue: queue) { channel in
            channels.append(channel)
            channel.onLine = { line in
                lines.append(line)
                served.fulfill()
            }
        }
        defer { sut.stop() }

        let silent = try UnixSocketListener.connect(path: path, queue: queue)   // never sends
        let talker = try UnixSocketListener.connect(path: path, queue: queue)
        talker.send(#"{"after":"silence"}"#)

        wait(for: [served], timeout: 10)
        XCTAssertEqual(lines, [#"{"after":"silence"}"#],
                       "a silent peer must not silence the listener")

        // And the silent connection must still be closable rather than leaked forever.
        XCTAssertGreaterThanOrEqual(channels.count, 1)
        silent.close()
    }

    /// A client that vanishes halfway through a message must not produce a phantom line, and its
    /// connection must be reaped. Delivering `{"partial":` as if it were a message is how a protocol
    /// answers something nobody asked.
    func testAClientThatDisconnectsMidMessageDeliversNoPartialLine() throws {
        let path = temporaryPath()
        let queue = DispatchQueue(label: "crab.adversarial.mideath")
        let reaped = expectation(description: "server observed the mid-message disconnect")
        nonisolated(unsafe) var lines: [String] = []

        let sut = try listener(path: path, queue: queue) { channel in
            channel.onLine = { lines.append($0) }
            channel.onClose = { reaped.fulfill() }
        }
        defer { sut.stop() }

        guard let fd = connectRaw(path: path, nonBlocking: false) else {
            return XCTFail("could not open a raw client connection")
        }
        // Half a JSON object, no newline, then the peer dies.
        _ = [UInt8](#"{"partial":"#.utf8).withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        Thread.sleep(forTimeInterval: 0.3)
        Darwin.close(fd)   // abrupt: no shutdown, no final newline

        wait(for: [reaped], timeout: 10)
        XCTAssertTrue(lines.isEmpty, "a half-written message must never be delivered as a line")
    }

    // MARK: Back-pressure

    /// A peer that stops reading must not be able to make `send` spin forever. The channel's write
    /// loop gives a bounded number of retries and then tears the connection down; this test fills the
    /// kernel buffer with a peer that never reads and asserts the whole thing terminates on its own
    /// within a hard wall-clock budget.
    func testSendGivesUpAgainstAPeerThatStopsReading() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0,
                       "could not create a socketpair")
        // See `connectRaw`: the write path must not be able to kill the test process with SIGPIPE.
        var one: Int32 = 1
        _ = setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        let queue = DispatchQueue(label: "crab.adversarial.backpressure")
        let closed = expectation(description: "the channel gave up and closed")
        nonisolated(unsafe) var didClose = false
        nonisolated(unsafe) var calls = 0

        // Wrap one end; never read from the other. The far end is the "peer that stopped reading".
        let channel = UnixSocketChannel(fd: fds[0], queue: queue)
        channel.onClose = {
            didClose = true
            closed.fulfill()
        }

        let block = String(repeating: "B", count: 512 * 1024)
        let start = Date()
        // Keep offering data. Once the kernel buffer is full, `send` retries a bounded number of
        // times (~2s) and then closes the channel.
        while !didClose, Date().timeIntervalSince(start) < 25 {
            channel.send(block)
            calls += 1
        }

        wait(for: [closed], timeout: 30)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertTrue(didClose, "send must give up on a peer that never reads")
        XCTAssertLessThan(elapsed, 25, "the bounded retry must terminate promptly, not spin")
        XCTAssertLessThan(calls, 1_000, "the retry loop must not be an unbounded busy-spin")

        Darwin.close(fds[1])
    }

    /// After a channel has closed itself under back-pressure, further sends must be inert rather
    /// than writing into a descriptor the kernel may have reused.
    func testSendAfterForcedCloseIsInert() throws {
        var fds: [Int32] = [-1, -1]
        XCTAssertEqual(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)

        // The peer end is non-blocking so a race between `close()` and the cancel handler surfaces
        // as EAGAIN (retry) rather than parking the test thread in a blocking read.
        let flags = fcntl(fds[1], F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fds[1], F_SETFL, flags | O_NONBLOCK) }

        let queue = DispatchQueue(label: "crab.adversarial.inert")
        let channel = UnixSocketChannel(fd: fds[0], queue: queue)
        channel.close()
        // Must not trap, and must not touch the closed descriptor.
        channel.send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)

        // The peer's end must eventually see a clean close (EOF), which is the observable proof the
        // wrapped descriptor died. `source.cancel()` is asynchronous, so poll rather than assume.
        var sawEOF = false
        var buffer = [UInt8](repeating: 0, count: 16)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let n = Darwin.read(fds[1], &buffer, buffer.count)
            if n == 0 { sawEOF = true; break }
            if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                usleep(20_000)
                continue
            }
            break
        }
        XCTAssertTrue(sawEOF, "the wrapped end must be closed; its peer sees EOF")

        Darwin.close(fds[1])
    }
}
