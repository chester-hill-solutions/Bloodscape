import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// One `MCPChannel` per connected client, speaking newline-delimited JSON-RPC over a Unix socket.
///
/// A Unix-domain socket rather than loopback TCP, and that is a deliberate choice worth recording
/// (`AGENT-SURFACE.md` §7). Tier 1 is *stdio*, which needs no authentication because the boundary is
/// the process; but the agent spawns `crab-mcp` while the browser is already running, so something
/// has to carry the handshake between two processes. Loopback TCP would make tier 1 depend on tier 2
/// — inverting the documented build order, and turning "zero network surface" into a token check
/// that must exist before the first tool does. `AF_UNIX` is not an internet socket at all; its
/// boundary is filesystem permissions, which is the same boundary stdio already has.
public final class UnixSocketChannel: MCPChannel, @unchecked Sendable {
    /// Receives one complete line. Invoked **synchronously on this channel's queue** (the one given
    /// to `init`), from the read source's drain — never on the caller's actor.
    ///
    /// The type cannot carry that rule: `MCPChannel` requires a non-`@Sendable` callback, and a
    /// settable property's sendability must match its requirement, so this stays unannotated — and
    /// the compiler will accept an actor-isolated closure in silence. The Swift 6 runtime will not:
    /// it asserts the executor when the closure runs and traps, a silent SIGTRAP that took down
    /// `swift test` with zero tests completed (`PageSessionTransportTests`). Assign
    /// `{ @Sendable … in … }` — that detaches the closure from the enclosing actor and puts every
    /// capture through the sendability check — and synchronise any state the handler touches; the
    /// lock-protected inboxes in the transport tests are the shape to copy.
    public var onLine: ((String) -> Void)?

    /// The connection is gone. Reached from `close()`, which can run on this channel's read queue,
    /// on a writer's thread when `send` gives up on a stalled peer, or wherever the owner calls it.
    /// Same contract as `onLine`: nonisolated and self-synchronising.
    public var onClose: (() -> Void)?

    private let fd: Int32
    private let queue: DispatchQueue
    /// Kernel-reported identity of the peer, captured while the descriptor is still the one just
    /// accepted. Nil on a non-Darwin build, or when the kernel cannot answer.
    public let peerIdentity: PeerIdentity?
    private var readSource: DispatchSourceRead?
    private var buffer = Data()
    /// How far `emitCompleteLines` has already searched for a newline. Rescanning from zero on every
    /// read made a large message quadratic — an independent verifier measured ~140-300 KB/s, i.e.
    /// roughly thirty seconds to reach the 4 MiB cap. The search resumes instead of restarting.
    private var scannedUpTo = 0
    private var closed = false
    /// Serialises writers. The channel has two of them by design: `MCPServer` answers on this
    /// channel's read queue, and events are delivered from whichever thread observed the change. Two
    /// partial writes interleaving would splice one JSON line into another, and the client would drop
    /// both — the worst failure shape, because every single message is individually well-formed code.
    private let writeLock = NSLock()

    /// Upper bound on a single un-terminated message. A client that streams garbage without ever
    /// sending a newline must not be able to grow our heap until the app dies.
    private static let maxBufferedBytes = 4 * 1024 * 1024

    public init(fd: Int32, queue: DispatchQueue) {
        self.fd = fd
        self.queue = queue
        // Read before anything can close or hand the descriptor on. The status record needs to name
        // the holder, and only the accepted fd can answer who that is without trusting the client.
        self.peerIdentity = PeerIdentity.read(fd: fd)

        // Non-blocking so a read source can never park the queue waiting for bytes that a peer
        // promised but did not send.
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        // Without this, a client that vanishes mid-response makes `write` raise SIGPIPE, whose default
        // action is to kill the process — so a client disconnecting could take the *browser* with it.
        // The code previously relied on the app happening to have SIGPIPE ignored, which is not a
        // guarantee this layer can make. With the option set, the same case returns EPIPE and we close
        // the connection, which is the intended behaviour.
        var noSignal: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        // The handler captures `self` **strongly**, deliberately. A connection must not be destroyed
        // because whoever accepted it did not keep a reference: that failure is invisible — the
        // socket stays open, the peer waits forever, and nothing is ever delivered or reported. The
        // channel is therefore kept alive by its own read source, and `close()` is the only way it
        // ends (it cancels the source, which releases the handler and so the channel).
        source.setEventHandler { [self] in drain() }
        // The descriptor is captured by value, not through `self`. Two reasons: the close must happen
        // even if this channel is already being deallocated, and routing it through a `closed` flag
        // is how the first version of this leaked every connection — it set the flag *before*
        // cancelling, so the guard here decided the socket was already closed and never closed it.
        // A peer then waited forever on a connection nobody would ever finish.
        let descriptor = fd
        source.setCancelHandler { Darwin.close(descriptor) }
        readSource = source
        source.resume()
    }

    public func send(_ line: String) {
        writeLock.lock()
        if closed { writeLock.unlock(); return }
        var bytes = Array(line.utf8)
        bytes.append(0x0A)
        var offset = 0
        // A write can be short when the peer is not reading. Retrying immediately would spin the
        // queue at 100% while achieving nothing, so a full buffer gets bounded back-pressure and
        // then a refusal — a client that stops reading must not be able to wedge the app.
        var stalls = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { raw -> Int in
                Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
            }
            if written > 0 {
                offset += written
                stalls = 0
                continue
            }
            if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                stalls += 1
                if stalls > 200 {
                    // Unlock before closing: `close` takes the same lock and calls `onClose`, which is
                    // allowed to re-enter a send through the host's teardown path.
                    writeLock.unlock()
                    close()
                    return
                }
                usleep(10_000)
                continue
            }
            // A broken pipe means the client is gone. Tear down rather than retry.
            writeLock.unlock()
            close()
            return
        }
        writeLock.unlock()
    }

    public func close() {
        writeLock.lock()
        if closed { writeLock.unlock(); return }
        closed = true
        let source = readSource
        readSource = nil
        writeLock.unlock()
        if let source {
            // Cancel runs the handler that closes the descriptor. Closing it here as well would
            // double-close, which on a socket can tear down an unrelated descriptor that the kernel
            // has since reused.
            source.cancel()
        } else {
            Darwin.close(fd)
        }
        onClose?()
    }

    private func drain() {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                if buffer.count > Self.maxBufferedBytes {
                    // Refuse rather than buffer indefinitely: an unbounded read buffer is a denial
                    // of service that looks like nothing at all in a log.
                    close()
                    return
                }
                emitCompleteLines()
                continue
            }
            if count == 0 {
                // Orderly shutdown from the peer.
                emitCompleteLines()
                close()
                return
            }
            if errno == EAGAIN || errno == EWOULDBLOCK { return }
            close()
            return
        }
    }

    /// Splits on newline and hands each complete message on. A partial trailing message stays in the
    /// buffer, because MCP over stdio is newline-delimited and a client may write in fragments.
    private func emitCompleteLines() {
        while true {
            let searchStart = buffer.index(buffer.startIndex, offsetBy: min(scannedUpTo, buffer.count))
            guard let newline = buffer[searchStart...].firstIndex(of: 0x0A) else {
                // No terminator yet: remember how much has been ruled out, so the next chunk only
                // looks at what is new.
                scannedUpTo = buffer.count
                return
            }
            let lineData = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            scannedUpTo = 0
            guard let line = String(data: Data(lineData), encoding: .utf8) else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            onLine?(trimmed)
        }
    }
}

/// Accepts connections on a Unix-domain socket.
///
/// The path lives under the application-support directory so its permissions are the user's, which
/// is the entire access control story for tier 1 — there is no token, by design (§7).
public final class UnixSocketListener {
    public enum Failure: Error, CustomStringConvertible {
        case socketFailed(Int32)
        case pathTooLong(Int, Int)
        case bindFailed(Int32, String)
        case listenFailed(Int32)
        case notConnected(Int32)

        public var description: String {
            switch self {
            case .socketFailed(let code): "socket() failed: \(String(cString: strerror(code)))"
            case .pathTooLong(let length, let limit):
                "socket path is \(length) bytes, over the \(limit)-byte limit for AF_UNIX"
            case .bindFailed(let code, let path):
                "bind(\(path)) failed: \(String(cString: strerror(code)))"
            case .listenFailed(let code): "listen() failed: \(String(cString: strerror(code)))"
            case .notConnected(let code): "connect() failed: \(String(cString: strerror(code)))"
            }
        }
    }

    /// `sockaddr_un.sun_path` is 104 bytes on Darwin, and that includes the terminator.
    private static let maxPathBytes = 103

    public let path: String
    private let queue: DispatchQueue
    private let onConnection: (UnixSocketChannel) -> Void
    private var listenSource: DispatchSourceRead?
    private var listenFD: Int32 = -1

    public init(path: String, queue: DispatchQueue, onConnection: @escaping (UnixSocketChannel) -> Void) throws {
        self.path = path
        self.queue = queue
        self.onConnection = onConnection

        let length = path.utf8.count
        guard length <= Self.maxPathBytes else {
            throw Failure.pathTooLong(length, Self.maxPathBytes)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.socketFailed(errno) }

        // A socket file outlives the process that made it, so a crashed run leaves a path that
        // cannot be bound again. Removing it is correct here: the path is ours by construction.
        Darwin.unlink(path)

        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Self.maxPathBytes + 1) { destination in
                _ = strcpy(destination, path)
            }
        }

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(fd, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            Darwin.close(fd)
            throw Failure.bindFailed(code, path)
        }

        // 4 was too small: an independent verifier saw 24/30 back-to-back connections refused as
        // ECONNREFUSED under a burst, which a legitimate client reconnecting quickly would also hit.
        guard Darwin.listen(fd, 64) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw Failure.listenFailed(code)
        }

        // Owner-only. The socket is the credential; anything that can open it can drive the
        // browser, so it must not be group- or world-reachable.
        _ = Darwin.chmod(path, 0o600)

        listenFD = fd
    }

    public func start() {
        guard listenFD >= 0, listenSource == nil else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.setCancelHandler { [weak self] in self?.tearDownListener() }
        listenSource = source
        source.resume()
    }

    public func stop() {
        listenSource?.cancel()
        listenSource = nil
    }

    /// Closes the listening socket and removes its path — **but only if the path is still ours**.
    ///
    /// The cancel handler runs asynchronously on `queue`, so a rebind on another thread (a
    /// `UnixSocketListener(path:)` does `unlink`-then-`bind`) can finish *before* this runs. Unlinking
    /// unconditionally then deletes the **new** listener's socket file, and that is not a theoretical
    /// race: it made `testBindingTheSamePathTwiceReplacesTheStaleSocketFile` fail intermittently — a
    /// gate that lies, which this project treats as worse than no gate.
    ///
    /// Identity is the inode. An `AF_UNIX` socket file has a unique `st_dev`/`st_ino`, so `lstat` on the
    /// path matching the `fstat` taken **before** the close proves the path still names the socket this
    /// listener created; anything else at that path belongs to someone else and is left alone.
    private func tearDownListener() {
        guard listenFD >= 0 else { return }
        let fd = listenFD
        let ours = Self.socketIdentity(ofDescriptor: fd)
        Darwin.close(fd)
        listenFD = -1
        if let ours, Self.socketIdentity(ofPath: path) == ours {
            Darwin.unlink(path)
        }
    }

    private struct SocketIdentity: Equatable {
        var device: dev_t
        var inode: ino_t
    }

    private static func socketIdentity(ofDescriptor fd: Int32) -> SocketIdentity? {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        return SocketIdentity(device: info.st_dev, inode: info.st_ino)
    }

    private static func socketIdentity(ofPath path: String) -> SocketIdentity? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return SocketIdentity(device: info.st_dev, inode: info.st_ino)
    }

    private func acceptOne() {
        let client = Darwin.accept(listenFD, nil, nil)
        guard client >= 0 else { return }
        // One serial queue *per connection*, not the listener's queue. Sharing the listener's
        // queue (and through it every connection's `onLine` handler) meant a tool call that blocks
        // its thread — a page read waits up to 5 s on the main actor (`blockingMainActorRead`),
        // a `wait_for_navigation` up to its budget — blocked *every* other session's calls behind
        // it. Two tabs driven at once therefore failed together (`#73`): the second build never
        // got to run.
        //
        // Per-connection queues keep the guarantee `MCPServer` actually needs — one channel, one
        // thread, in order, so responses never reorder within a session — while letting different
        // sessions interleave. Cross-session shared state (the registry, the audit log, the
        // journal, the broadcaster, the model on the main actor) is already lock-guarded or
        // main-actor-isolated, so it does not need the socket queue to be global. This matches the
        // tier-2 path, which already gives every HTTP connection its own queue.
        //
        // The new queue is suspended until `onConnection` has registered the session: registration
        // (`stdioConnections` insert, reserved-slot claim) must happen-before the first `receive`
        // on that connection, or a fast `initialize` can race it and be answered as an
        // uninitialized session. Suspending the connection queue — not the listener's — restores
        // that ordering without serializing different connections.
        let connectionQueue = DispatchQueue(label: "crab.agent-surface.conn.\(client)")
        connectionQueue.suspend()
        let channel = UnixSocketChannel(fd: client, queue: connectionQueue)
        onConnection(channel)
        connectionQueue.resume()
    }

    /// Connects to a listener. Used by the `crab-mcp` proxy, which is why it lives here rather than
    /// being re-derived from `socket(2)` in the executable.
    public static func connect(path: String, queue: DispatchQueue) throws -> UnixSocketChannel {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.socketFailed(errno) }

        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: maxPathBytes + 1) { destination in
                _ = strcpy(destination, path)
            }
        }

        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.connect(fd, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let code = errno
            Darwin.close(fd)
            throw Failure.notConnected(code)
        }

        return UnixSocketChannel(fd: fd, queue: queue)
    }
}
