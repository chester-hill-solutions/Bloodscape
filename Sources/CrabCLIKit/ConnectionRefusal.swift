import Foundation

/// What `crab` reports when the browser closes the socket before the MCP handshake.
///
/// A closed handshake is a refusal, not a crash (`FIELD-NOTES-14.md` §3). The browser serves a
/// bounded number of clients, and closing the connection is how it says "no"; the CLI's job is to
/// name the refusal and exit non-zero. The decision lives here, apart from `main.swift`, because it
/// is the branch that must do nothing but print and exit: every message it can return is written
/// through `CLIStderr`, so a slot-full refusal survives a dead pty instead of aborting.
///
/// The capacity text itself is not restated here. `AgentStatus.capacityRefusalMessage` already names
/// the holders and the reclaim advice, and a second copy would drift.
public enum ConnectionRefusal {

    /// A message and the exit code that goes with it. The default is the CLI's ordinary error code
    /// (`fail`'s), because a refusal is an error the person can act on, not an internal failure.
    public struct Report: Equatable, Sendable {
        public let message: String
        public let exitCode: Int32

        public init(message: String, exitCode: Int32 = 2) {
            self.message = message
            self.exitCode = exitCode
        }
    }

    /// The refusal for a handshake the browser closed.
    ///
    /// - Parameters:
    ///   - readOnly: which socket was attempted. The observer socket has its own capacity, and its
    ///     refusal must not tell a person to reclaim a writer session.
    ///   - readOnlyClients: observers reported by the status record, or `0` when it could not be read.
    ///   - readOnlyCapacity: the observer capacity from the record, or `0` when it could not be read.
    ///     A capacity is claimed only when the record actually published one, so an unreadable status
    ///     produces "retry" and never a bogus "0 of 0 observers".
    ///   - atWriterCapacity: `AgentStatus.isAtStdioCapacity`, i.e. the writer socket would refuse
    ///     every further client — harness slots full *and* the reserved one-shot slot taken.
    ///   - capacityMessage: `AgentStatus.capacityRefusalMessage` for this socket, when it produced one.
    ///   - socketPath: the socket that refused, so the message is actionable.
    public static func report(
        readOnly: Bool,
        readOnlyClients: Int = 0,
        readOnlyCapacity: Int = 0,
        atWriterCapacity: Bool = false,
        capacityMessage: String? = nil,
        socketPath: String
    ) -> Report {
        if readOnly {
            if readOnlyCapacity > 0, readOnlyClients >= readOnlyCapacity {
                return Report(message: """
                    the read-only socket already serves \(readOnlyClients) observers \
                    (capacity \(readOnlyCapacity)).
                      Close one and retry. The writer sessions are unaffected.
                      Socket: \(socketPath)
                    """)
            }
            return Report(message: """
                the browser closed the read-only connection before the handshake.
                  Run `crab status`; if the browser is healthy, retry.
                  Socket: \(socketPath)
                """)
        }
        if atWriterCapacity, let capacityMessage {
            return Report(message: capacityMessage)
        }
        return Report(message: """
            the browser closed the connection before the handshake.
              It may be shutting down or at capacity; run `crab status` and retry.
              Socket: \(socketPath)
            """)
    }
}
