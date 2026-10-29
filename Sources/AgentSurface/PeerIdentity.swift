import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// Who is on the other end of an accepted Unix-domain socket.
///
/// Captured from the **accepted descriptor** before the channel is handed on, using the kernel's
/// answer rather than anything the client says about itself. That distinction is the point: the
/// status record exists so a person can decide whether to reclaim the socket, and a process that
/// could name itself `crab` while being something else would make that decision unsafe.
public struct PeerIdentity: Sendable, Equatable {
    /// The peer's process id, from `getsockopt(SOL_LOCAL, LOCAL_PEERPID)`.
    public var pid: Int32
    /// The peer's executable path, from `proc_pidpath`. `nil` when the kernel would not say — the
    /// process may have exited, or the caller may lack the right to inspect it.
    public var executable: String?
    /// The peer's start time, from `proc_pidinfo(PROC_PIDTBSDINFO)`. Paired with `pid` it distinguishes
    /// a live holder from a recycled pid.
    public var startedAt: Date?

    public init(pid: Int32, executable: String?, startedAt: Date?) {
        self.pid = pid
        self.executable = executable
        self.startedAt = startedAt
    }

    /// Reads the peer identity from a connected socket descriptor. Returns `nil` rather than a
    /// guessed pid when the kernel cannot answer: an unknown holder is a state the caller reports,
    /// not one it invents.
    public static func read(fd: Int32) -> PeerIdentity? {
        #if canImport(Darwin)
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        // `SOL_LOCAL` is 0 on Darwin; spelled through the constant when the SDK exposes it.
        let level = Int32(SOL_LOCAL)
        guard getsockopt(fd, level, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else {
            return nil
        }

        // `PROC_PIDPATHINFO_MAXSIZE` is a C macro the Swift importer does not expose; it is
        // `4 * MAXPATHLEN`, and 4096 is that value on Darwin.
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let executable = pathLength > 0 ? String(cString: pathBuffer) : nil

        var info = proc_bsdinfo()
        let infoSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        let read = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize)
        let startedAt = read == infoSize
            ? Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
            : nil

        return PeerIdentity(pid: pid, executable: executable, startedAt: startedAt)
        #else
        return nil
        #endif
    }
}
