import Foundation

#if canImport(Darwin)
// `Darwin` is imported for `write`, `close`, `dup`, `shutdown` and `setsockopt`. This module sits
// above the engine seam and touches no CEF type — it is sockets, which is what tier 2 already is.
import Darwin
#endif

/// One open `GET /mcp` server-to-client stream, and the socket it owns.
///
/// ### Why this needed reconciling with the transport's own rule
///
/// `LoopbackHTTPServer` is deliberately **one request per connection**: a second request on the wire
/// can never be mistaken for part of the first, because there is no second request — the connection is
/// gone. A stream is the one response that has to *outlive* its request, which is why the roadmap calls
/// this the risk in M5b: it changes a component whose current shape *is* a security property.
///
/// The reconciliation leaves that property intact. The connection writes the response head, `dup`s its
/// descriptor, closes its own, and hands the **duplicate** to this object. The connection still served
/// exactly one request and then went away; the socket simply lives on in a second owner that no request
/// handler is responsible for. Nothing about the accept loop, the framing or the refusal of pipelining
/// changed.
///
/// ### Why it is bounded three ways
///
/// A socket that never ends is exactly the resource an attacker wants, so nothing here is unbounded:
///
///   * a **heartbeat**, so a silent stream is a live one and an intermediary cannot reason the
///     connection into timing out;
///   * a hard **maximum lifetime**, so no stream is forever;
///   * an immediate close on the kill switch or the session's `DELETE`, so revocation is real.
///
/// And the write path gives up on a peer that stops reading, with the same bounded back-pressure the
/// Unix channel uses — a stalled reader must not be able to wedge a queue.
final class HTTPEventStream: @unchecked Sendable {

    /// How often a comment frame is sent when nothing else is. Comments (`: …`) are part of the SSE
    /// wire format precisely so a keep-alive is not mistaken for an event by a client.
    static let defaultHeartbeat: TimeInterval = 15

    /// The longest a stream may live. Half an hour is far longer than any agent turn and short enough
    /// that a leaked stream is not a leak forever.
    static let defaultMaxLifetime: TimeInterval = 1800

    /// Frames that arrived between `subscribe` and `attach`. The window is real — the handler
    /// subscribes, then the connection writes the head and attaches — and an event dropped in it would
    /// be an act loop that sometimes does not fire. Bounded, because a subscriber that never attaches
    /// must not be able to grow this without limit.
    private static let maxPendingFrames = 64

    private let lock = NSLock()
    private let queue: DispatchQueue
    private let heartbeatInterval: TimeInterval
    private let maxLifetime: TimeInterval

    private var fd: Int32 = -1
    private var closed = false
    private var pending: [String] = []
    private var heartbeatTimer: DispatchSourceTimer?
    private var lifetimeTimer: DispatchSourceTimer?

    /// Called once when the stream ends for any reason, so the broadcaster can forget it.
    var onClose: (@Sendable () -> Void)?

    init(
        queue: DispatchQueue,
        heartbeat: TimeInterval = HTTPEventStream.defaultHeartbeat,
        maxLifetime: TimeInterval = HTTPEventStream.defaultMaxLifetime
    ) {
        self.queue = queue
        self.heartbeatInterval = heartbeat
        self.maxLifetime = maxLifetime
    }

    var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    /// Takes ownership of the socket the connection handed over. Call once.
    ///
    /// The descriptor is a `dup` of the connection's, so the connection closing its own end is what
    /// hands the socket over rather than what ends it.
    func attach(fd newDescriptor: Int32) {
        let flags = fcntl(newDescriptor, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(newDescriptor, F_SETFL, flags | O_NONBLOCK) }
        // Same reason as the Unix channel: a client that vanishes mid-write would otherwise raise
        // SIGPIPE, whose default action kills the process — a disconnect taking the browser with it.
        var noSignal: Int32 = 1
        _ = setsockopt(newDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))

        lock.lock()
        guard !closed else {
            lock.unlock()
            Darwin.close(newDescriptor)
            return
        }
        fd = newDescriptor
        let buffered = pending
        pending.removeAll()
        lock.unlock()

        startTimers()
        // Anything that arrived before the socket existed goes out first, in the order it arrived.
        for frame in buffered { send(frame) }
    }

    /// Sends one already-framed SSE payload. Queued on the stream's serial queue, so frames keep their
    /// order; buffered if the socket is not attached yet; dropped if the stream is already closed.
    func send(_ frame: String) {
        lock.lock()
        if closed { lock.unlock(); return }
        if fd < 0 {
            if pending.count < Self.maxPendingFrames { pending.append(frame) }
            lock.unlock()
            return
        }
        lock.unlock()
        queue.async { [self] in write(frame) }
    }

    /// Ends the stream and closes the socket. Idempotent: the guard makes a second call a no-op.
    func close() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        let target = fd
        fd = -1
        lock.unlock()

        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        lifetimeTimer?.cancel()
        lifetimeTimer = nil

        if target >= 0 {
            // Half-close first so the client sees EOF immediately rather than waiting for the kernel
            // to tear the connection down.
            _ = Darwin.shutdown(target, SHUT_RDWR)
            Darwin.close(target)
        }
        onClose?()
    }

    // MARK: Private

    private func startTimers() {
        let beat = DispatchSource.makeTimerSource(queue: queue)
        beat.schedule(deadline: .now() + heartbeatInterval, repeating: heartbeatInterval)
        beat.setEventHandler { [weak self] in self?.send(": keep-alive\n\n") }
        heartbeatTimer = beat
        beat.resume()

        let end = DispatchSource.makeTimerSource(queue: queue)
        end.schedule(deadline: .now() + maxLifetime)
        end.setEventHandler { [weak self] in self?.close() }
        lifetimeTimer = end
        end.resume()
    }

    /// The bounded write loop. The lock is held across it deliberately: releasing it would let `close`
    /// close the descriptor while a write was in flight, and a descriptor the kernel has since reused
    /// is how a write lands on an unrelated file. The stall cap bounds how long `close` can wait for
    /// it, which is why the cap is small.
    private func write(_ frame: String) {
        lock.lock()
        guard !closed, fd >= 0 else { lock.unlock(); return }

        let bytes = Array(frame.utf8)
        var offset = 0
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
                // ~1 s of no progress: the peer has stopped reading. Give up rather than wedge.
                if stalls > 100 { break }
                usleep(10_000)
                continue
            }
            break   // Broken pipe, reset: the peer is gone.
        }
        let couldNotFinish = offset < bytes.count
        lock.unlock()

        // A half-written frame is a corrupt stream, so either way this stream is over. Closed outside
        // the lock, because `close` takes it too — and because a stream that failed to write is a
        // stream the broadcaster must forget.
        if couldNotFinish { close() }
    }
}
