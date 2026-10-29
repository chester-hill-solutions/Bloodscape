import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// The `crab repl` input contract: a terminal is a session, a pipe nobody writes is not.
///
/// The session-5 field notes record a day-old repl holding the single client socket. Part of the fix
/// is a lease (the caller's idle timeout), and the other part is refusing to start on input that can
/// never produce a line. A FIFO with no writer is the second case: the process is alive, the socket is
/// held, and nothing will ever be typed into it.
public enum ReplInput {

    /// Why this descriptor must not be used as a repl, or `nil` when it is usable.
    ///
    /// Only a FIFO with **no writer** is refused. A pipe with a live writer that has not typed yet is
    /// a legitimate (if unusual) session, and a terminal is the normal case.
    public static func refuseReason(fd: Int32 = STDIN_FILENO) -> String? {
        #if canImport(Darwin)
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        guard (info.st_mode & S_IFMT) == S_IFIFO else { return nil }

        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&descriptor, 1, 0)
        let hungUp = ready > 0 && (descriptor.revents & Int16(POLLHUP)) != 0
            && (descriptor.revents & Int16(POLLIN)) == 0

        // macOS does not report `POLLHUP` on a FIFO whose writer has gone; it reports the descriptor
        // readable and `read` returns zero. `FIONREAD == 0` distinguishes that EOF from a live writer
        // that simply has not typed yet, which must not be refused.
        var atEOF = false
        if !hungUp, DescriptorReadiness.isReadable(fd) {
            var available: Int32 = 0
            // `FIONREAD` is a C macro the Swift importer does not expose; this is its Darwin value.
            let fionread: UInt = 0x4004_667f
            atEOF = ioctl(fd, fionread, &available) == 0 && available == 0
        }
        guard hungUp || atEOF else { return nil }
        return """
            stdin is a FIFO with no writer, so this repl can never receive a line.
              It would hold the browser's single client slot until it is killed.
              Use `crab exec <tool>` for one call, or attach the repl to a terminal.
            """
        #else
        return nil
        #endif
    }
}

/// `poll` is the reader's wait mechanism, but macOS reports a FIFO at EOF as merely readable. A
/// zero-timeout `select` is the portable-enough probe for "there is something to read (or EOF) now".
enum DescriptorReadiness {
    static func isReadable(_ fd: Int32) -> Bool {
        #if canImport(Darwin)
        var set = fd_set()
        let index = Int(fd) / 32
        let mask: Int32 = 1 << (Int(fd) % 32)
        withUnsafeMutablePointer(to: &set.fds_bits) { pointer in
            pointer.withMemoryRebound(to: Int32.self, capacity: 32) { bits in
                if index < 32 { bits[index] |= mask }
            }
        }
        var timeout = timeval(tv_sec: 0, tv_usec: 0)
        return select(fd + 1, &set, nil, nil, &timeout) > 0
        #else
        return false
        #endif
    }
}

/// Reads newline-delimited input with an idle deadline.
///
/// `readLine()` blocks forever, which is exactly how a repl outlives the person who started it. This
/// reader polls instead, so "no input for an hour" is a decision the process can make. It also treats
/// EOF as EOF rather than spinning on a dead descriptor.
public struct ReplInputReader {

    public enum ReadResult: Equatable, Sendable {
        case line(String)
        case eof
        case idleTimeout
    }

    private var buffer = Data()

    public init() {}

    /// Reads one line. `timeout` is the idle budget: it resets whenever bytes arrive, so a slow but
    /// live session is not cut off mid-line. `nil` waits indefinitely.
    public mutating func nextLine(
        fd: Int32 = STDIN_FILENO,
        timeout: TimeInterval?
    ) -> ReadResult {
        if let line = takeLine() { return .line(line) }

        var deadline = timeout.map { Date().addingTimeInterval($0) }
        while true {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let waitMilliseconds: Int32
            if let deadline {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { return .idleTimeout }
                waitMilliseconds = Int32(min(remaining * 1000, 60_000))
            } else {
                waitMilliseconds = -1
            }

            let ready = poll(&descriptor, 1, waitMilliseconds)
            if ready < 0 {
                if errno == EINTR { continue }
                return finishBuffered()
            }

            let events = descriptor.revents
            // macOS may report a FIFO at EOF as readable through `select` while `poll` says nothing.
            let readable = (ready > 0 && (events & Int16(POLLIN)) != 0)
                || (ready == 0 && DescriptorReadiness.isReadable(fd))
            if readable {
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = read(fd, &chunk, chunk.count)
                if count > 0 {
                    buffer.append(contentsOf: chunk[0..<count])
                    deadline = timeout.map { Date().addingTimeInterval($0) }
                    if let line = takeLine() { return .line(line) }
                    continue
                }
                if count == 0 { return finishBuffered() }
                if errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return finishBuffered()
            }
            if ready > 0 && (events & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                return finishBuffered()
            }
        }
    }

    private mutating func takeLine() -> String? {
        guard let newline = buffer.firstIndex(of: 0x0A) else { return nil }
        let line = buffer[buffer.startIndex..<newline]
        buffer.removeSubrange(buffer.startIndex...newline)
        return String(decoding: line, as: UTF8.self)
            .trimmingCharacters(in: .newlines)
    }

    private mutating func finishBuffered() -> ReadResult {
        guard !buffer.isEmpty else { return .eof }
        let line = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll()
        return .line(line.trimmingCharacters(in: .newlines))
    }
}
