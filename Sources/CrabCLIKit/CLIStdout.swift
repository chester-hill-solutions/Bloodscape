import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// The CLI's stdout writer for the repl, where output must arrive **now** rather than at exit.
///
/// stdout is **block-buffered** whenever it is not a terminal. That is invisible to a one-shot verb —
/// `exit` flushes — and wrong for a long-lived loop: a piped `crab repl` held every tool result in the
/// C library's buffer until the process ended, which for a repl someone is driving through a pipe is
/// exactly when they no longer need it (`FIELD-NOTES-13.md` §2). The note's own reproduction shows the
/// symptom plainly: the prompt and the note arrive, the JSON never does, and the caller waits forever.
///
/// So this writes the line and flushes it. It is deliberately separate from ``CLIStderr``: stderr is
/// unbuffered and already uses a non-raising `write(2)`, while stdout is a normal buffered stream whose
/// only problem is that nobody flushed it.
///
/// The `stream` parameter exists so the behaviour can be tested against a real buffered `FILE*` on a
/// pipe. A test cannot assert anything about the process's own stdout without capturing the runner's,
/// and capturing it would test the runner rather than this code.
public enum CLIStdout {

    /// Writes `text` followed by a newline to `stream` (the process's stdout by default) and flushes.
    public static func writeLine(_ text: String, to stream: UnsafeMutablePointer<FILE>? = nil) {
        let target = stream ?? stdout
        fputs(text, target)
        fputc(0x0A, target)
        // The whole point: without this the bytes sit in the buffer until the stream is closed.
        fflush(target)
    }
}
