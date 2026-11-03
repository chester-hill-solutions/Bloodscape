import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// The CLI's only stderr writer. Every message `crab` prints goes through here, because the obvious
/// API cannot be used in this process.
///
/// `FileHandle.standardError.write(_:)` is the *raising* API: when the write fails it raises an
/// `NSException`, and an uncaught exception in a command-line tool is `SIGABRT` — the
/// `Abort trap: 6` in the field crash reports (`FIELD-NOTES-14.md` §3). The failure is not exotic:
/// once the parent closes the pty master, every write to the slave fails with `EIO`, which is
/// exactly the state a `crab` invocation is in when the wrapper that spawned it has gone away. A
/// refusal message must never be able to kill the process that is reporting the refusal, so this
/// helper uses the raw `write(2)` syscall, where a dead descriptor is just an error code and the
/// caller keeps the exit status it chose.
///
/// Two failures are deliberately swallowed rather than reported:
///
/// - `EINTR` is retried, because an interrupted write is not a full descriptor.
/// - `EPIPE`, `EIO`, `EBADF` — and anything else — end the write. There is nowhere left to report
///   them: stderr is the channel that just failed, and the CLI still has an exit code to give.
///
/// `SIGPIPE` is ignored once, before the first write. Without that, a message written to a pipe
/// whose reader has exited terminates the CLI by signal — the same "a log line killed the tool"
/// failure one layer below the exception, and just as invisible to the caller. `SO_NOSIGPIPE` is not
/// an option here: it exists only on sockets, not on the pipes and ptys stderr actually uses.
///
/// Reaching for `FileHandle.standardError` here out of habit re-introduces both failures.
public enum CLIStderr {

    /// Writes `message` verbatim — no newline is added — and reports whether every byte was accepted.
    ///
    /// The result exists for tests and for a caller that cares; no caller in the CLI branches on it,
    /// because a CLI whose stderr has gone still has a decision to finish making.
    @discardableResult
    public static func write(_ message: String, fd: Int32 = STDERR_FILENO) -> Bool {
        ignoreSIGPIPE()
        let bytes = Array(message.utf8)
        guard !bytes.isEmpty else { return true }
        return bytes.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(
                    fd, raw.baseAddress!.advanced(by: offset), raw.count - offset
                )
                if written > 0 {
                    offset += written
                    continue
                }
                if written < 0 && errno == EINTR { continue }
                // EBADF/EIO/EPIPE, or a short write that could not make progress: undeliverable.
                return false
            }
            return true
        }
    }

    /// `signal(2)` is process-wide and applied once. The CLI has no other use for `SIGPIPE`, and a
    /// `static let` gives the "exactly once" guarantee without a lock of our own.
    private static let ignoredSIGPIPE: Void = {
        _ = signal(SIGPIPE, SIG_IGN)
    }()

    private static func ignoreSIGPIPE() {
        _ = ignoredSIGPIPE
    }
}
