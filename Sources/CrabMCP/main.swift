import AgentSurface
import Foundation

// crab-mcp — the tier-1 stdio front for a *running* crab-browser.
//
// The agent spawns this process and speaks MCP to its stdin/stdout (`AGENT-SURFACE.md` §7, tier 1).
// This binary owns no state and makes no decisions: it reads the discovery file to find the running
// browser's socket, connects, and copies lines in both directions. Two reasons for keeping it dumb.
// The protocol then has exactly one implementation, in the app, so the two ends cannot drift. And a
// bug here degrades to "the pipe is broken", which is visible, rather than to a subtly different
// protocol on one side, which is not.
//
// It is deliberately not a library: it exits, prints to stderr, and lets the agent's own logs carry
// the reason. A client that cannot attach needs to know *why* in one line.

// Do not deliver an immediate refusal until both callbacks are installed.
let queue = DispatchQueue(label: "crab-mcp")
queue.suspend()

private final class BridgeProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var hasResponse = false

    func receivedResponse() { lock.lock(); hasResponse = true; lock.unlock() }
    var isStarting: Bool { lock.lock(); defer { lock.unlock() }; return !hasResponse }
}
private let progress = BridgeProgress()
let discoveryURL = AgentSurfaceDiscovery.defaultURL()

/// The browser publishes the discovery file shortly after launch, so an agent that spawns this
/// process immediately can legitimately find nothing yet. Waiting briefly keeps a race from
/// presenting as "the browser is not running" while it is in fact still starting.
func loadDiscovery(timeout: TimeInterval = 15) -> AgentSurfaceDiscovery? {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        if let found = AgentSurfaceDiscovery.load(from: discoveryURL) { return found }
        Thread.sleep(forTimeInterval: 0.25)
    } while Date() < deadline
    return nil
}

guard let discovery = loadDiscovery() else {
    FileHandle.standardError.write(Data("""
        crab-mcp: no running crab-browser found.
          Looked for: \(discoveryURL.path)
          Start crab-browser first; it publishes this file on launch.

        """.utf8))
    exit(2)
}

// A stale file is worse than a missing one: it names a socket that no longer exists, and the
// resulting error is indistinguishable from "the browser crashed". Check the pid first.
if kill(discovery.pid, 0) != 0 {
    FileHandle.standardError.write(Data("""
        crab-mcp: \(discoveryURL.path) names pid \(discovery.pid), which is not running.
          That file is stale. Relaunch crab-browser.

        """.utf8))
    exit(2)
}

let socketPath = discovery.mcpSocketPath
let channel: UnixSocketChannel
do {
    channel = try UnixSocketListener.connect(path: socketPath, queue: queue)
} catch {
    FileHandle.standardError.write(Data("""
        crab-mcp: could not connect to \(socketPath)
          \(error)

        """.utf8))
    exit(2)
}

// Socket → stdout. Written through FileHandle rather than `print`, because stdout is a pipe here
// and `print`'s buffering would hold messages until exit — an agent waiting for a reply would hang.
// `@Sendable` and nonisolated on purpose: these run on the socket's queue, not the main actor.
// Without the annotation Swift 6 infers `@MainActor` from the enclosing top-level code and emits a
// data-race warning on every message — accurate about the mismatch, and it would be a real bug if the
// body touched main-actor state. It only writes to a file descriptor.
channel.onLine = { @Sendable line in
    progress.receivedResponse()
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

channel.onClose = { @Sendable in
    // A second writer is closed before the handshake. Name only a different, live holder from
    // this same browser launch/socket; an ordinary disconnect must never accuse our own session.
    if progress.isStarting,
       let status = AgentStatus.load(from: AgentStatus.defaultURL()),
       status.host.startedAt == discovery.startedAt,
       status.listener.socketPath == socketPath,
       let holderPID = status.stdioClient?.peerPid, holderPID != getpid(),
       kill(holderPID, 0) == 0,
       let message = status.holderRefusalMessage(socketPath: socketPath, expectedHostPID: discovery.pid) {
        FileHandle.standardError.write(Data(("crab-mcp: " + message + "\n").utf8))
        exit(2)
    }
    FileHandle.standardError.write(Data("crab-mcp: the browser closed the connection.\n".utf8))
    exit(0)
}
queue.resume()

// stdin → socket. A blocking `readLine` on a background queue is the whole input loop: the agent may
// write in fragments, and `readLine` already handles that, so there is nothing to hand-roll here.
DispatchQueue.global().async {
    while let line = readLine(strippingNewline: true) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        channel.send(trimmed)
    }
    // stdin closed: the agent is done with us. Exit rather than linger, so the socket is released
    // and the app can accept the next client.
    exit(0)
}

dispatchMain()
