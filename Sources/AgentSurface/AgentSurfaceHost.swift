import BaseKit
import EngineBridge
import Foundation

/// The app's state as the read-only tools need it.
///
/// A value bundle rather than a reference to the controller, because `AgentSurface` must not know
/// about `Features` (`AGENT-SURFACE.md` §9 — the surface depends on the state *model*, nothing more).
public struct AgentSurfaceState: Sendable {
    public var workspace: Workspace
    public var history: HistoryStore
    public var downloads: DownloadStore
    public var activeWindowID: WindowID

    public init(workspace: Workspace, history: HistoryStore, downloads: DownloadStore, activeWindowID: WindowID) {
        self.workspace = workspace
        self.history = history
        self.downloads = downloads
        self.activeWindowID = activeWindowID
    }
}

/// A tool call that cannot be answered. Distinct from a protocol error: the call was well-formed and
/// the tool ran, but the thing asked about does not exist.
public enum ToolCallError: Error, CustomStringConvertible, Equatable {
    case noSuchTab(String)
    case noSuchWindow(String)
    case unknownTool(String)
    case stateUnavailable

    public var description: String {
        switch self {
        case .noSuchTab(let id): "No tab with id \(id). Call list_tabs to see the ids that exist."
        case .noSuchWindow(let id): "No window with id \(id). Call list_windows to see the ids that exist."
        case .unknownTool(let name):
            "No tool named \(name). Call tools/list to see what this session may do."
        case .stateUnavailable: "The browser has no state yet — it may still be starting."
        }
    }
}

/// A rejected argument has to *say* what was wrong. The MCP server turns a thrown error into
/// `String(describing:)`, and the enum's default rendering is `outOfRange("limit", 999, 1...200)` —
/// accurate but machine-shaped, at the one moment a caller most needs to be told plainly.
extension ToolArgumentError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .missing(let field):
            "Missing required argument \(field)."
        case .notAnID(let field, let value):
            "\(field) is not an identifier: \(value)"
        case .unknownValue(let field, let value):
            "\(field) has an unsupported value: \(value)"
        case .outOfRange(let field, let value, let range):
            "\(field) must be between \(range.lowerBound) and \(range.upperBound), got \(value)"
        }
    }
}

/// Runs the tier-1 agent surface: a Unix-domain socket the `crab-mcp` front connects to, and the
/// discovery file that tells a client where that is.
///
/// Deliberately *not* a window, a menu item, or anything the user has to see: tier 1 needs no
/// consent because its boundary is the process and the socket's `0600` permissions
/// (`AGENT-SURFACE.md` §7). The visible indicator and the kill switch belong to tier 2, where a port
/// makes the surface reachable by something other than a process the user started.
public final class AgentSurfaceHost: @unchecked Sendable {
    public struct Configuration: Sendable {
        /// Where the workspace, cache and discovery file live. CEF writes `DevToolsActivePort` here.
        public var supportDirectory: URL
        /// Overrides the socket path. Only tests need this.
        public var socketPath: String?
        /// Whether to wait for CEF to publish its CDP port before writing the discovery file.
        public var waitForCDPPort: Bool

        public init(
            supportDirectory: URL,
            socketPath: String? = nil,
            waitForCDPPort: Bool = true
        ) {
            self.supportDirectory = supportDirectory
            self.socketPath = socketPath
            self.waitForCDPPort = waitForCDPPort
        }
    }

    /// Only one client at a time. A second connection is refused rather than queued: two agents
    /// interleaving on one browser is a state nobody can reason about, and the failure should be
    /// visible to the second one immediately.
    public private(set) var isClientConnected = false

    /// The live connection's server. Held because `MCPServer.attach` captures it weakly.
    private var server: MCPServer?

    /// §12's L0: the deterministic policy, evaluated on **every** call. Held here rather than in the
    /// tool implementations, because §12.1's point is that a harness is a *client* — authorization
    /// that lives in the client is bypassed by any other client.
    private let policy = PolicyEngine()

    /// §12's L4. Append-only, and digests rather than argument values, because argument values carry
    /// page-derived text back from an agent and an audit log is the wrong place to accumulate it.
    private var auditLog: AuditLog

    /// Tier 1 is stdio. Tier 2 mints a per-session grant on approval; until that exists the grant is
    /// fixed, and fixed at the least it can be.
    private let grantedTransport: SessionGrant.Transport = .stdio

    /// The live connection. The channel keeps itself alive while it is open (so a dropped reference
    /// can never silently kill a session), but the host tracks it as well: `isClientConnected` has to
    /// be truthful, and a kill switch needs something to close.
    private var clientChannel: UnixSocketChannel?

    private let configuration: Configuration
    /// Reads the app's state, on the main actor. The tools run on the socket's queue while the
    /// model is main-actor state, so the two have to be bridged explicitly rather than raced.
    private let stateProvider: @MainActor () -> AgentSurfaceState?
    private let identity: MCPServer.Identity
    private let queue = DispatchQueue(label: "crab.agent-surface")
    private var listener: UnixSocketListener?

    /// The socket path actually used, after the length fallback.
    public private(set) var socketPath: String = ""

    /// Must equal the `default` advertised in the `limit` schemas, which `ToolCatalog` owns and
    /// asserts. Duplicated rather than shared because `ToolCatalog`'s is private, and a *disagreeing*
    /// fallback would make `tools/list` a lie even while it is unreachable.
    private static let defaultLimit = 50

    /// The CDP port is published from here, not from the launch path: waiting on a file another
    /// process writes must never hold up the window appearing.
    private let publishQueue = DispatchQueue(label: "crab.agent-surface.publish")

    public init(
        configuration: Configuration,
        identity: MCPServer.Identity = .init(name: "crab-browser", version: "0.1", tools: true),
        stateProvider: @escaping @MainActor () -> AgentSurfaceState?
    ) {
        self.configuration = configuration
        self.identity = identity
        self.stateProvider = stateProvider
        self.auditLog = AuditLog(
            fileURL: configuration.supportDirectory.appendingPathComponent("audit.jsonl")
        )
    }

    public func start() {
        let path = chooseSocketPath()
        socketPath = path

        do {
            let listener = try UnixSocketListener(path: path, queue: queue) { [weak self] channel in
                self?.accept(channel)
            }
            listener.start()
            self.listener = listener
        } catch {
            // Not fatal. A browser that cannot offer an agent surface is still a browser, and the
            // failure belongs in the log rather than in the user's way.
            log("agent surface unavailable: \(error)")
            return
        }

        // Bound and accepting now; the discovery file — which has to wait for CEF's port — lands
        // shortly after, off the launch path.
        let directory = configuration.supportDirectory
        let shouldWait = configuration.waitForCDPPort
        publishQueue.async { [weak self] in
            self?.publishDiscovery(supportDirectory: directory, waitForPort: shouldWait)
        }
    }

    public func stop() {
        listener?.stop()
        listener = nil
    }

    // MARK: Connections

    private func accept(_ channel: UnixSocketChannel) {
        guard !isClientConnected else {
            log("a client is already connected; refusing the second")
            channel.close()
            return
        }
        isClientConnected = true
        clientChannel = channel

        // A fresh server per connection: it holds no session state beyond the channel, so this
        // avoids inventing re-attach semantics for something that has nothing to re-attach.
        let server = MCPServer(identity: identity, tools: ToolCatalog.readOnly) { [weak self] name, arguments in
            try self?.call(name, arguments: arguments) ?? "{}"
        }
        server.attach(channel)

        // Held, and this is not incidental: `attach` captures the server **weakly** on purpose (a
        // server and its channel reference each other by nature). A local here is deallocated the
        // moment the connection is accepted, after which every request is dropped in silence — the
        // failure looks exactly like a hung client.
        self.server = server

        // Composed, not replaced. `attach` installs its own `onClose` to stop delivering into a dead
        // socket; assigning ours afterwards without chaining it would quietly disable that, and
        // assigning ours *before* would mean it never ran at all — leaving the host certain that a
        // departed client is still connected, so it refuses every future one.
        let transportClosed = channel.onClose
        channel.onClose = { [weak self] in
            transportClosed?()
            self?.clientDisconnected()
        }
    }

    private func clientDisconnected() {
        server = nil
        clientChannel = nil
        isClientConnected = false
    }

    // MARK: Tool dispatch

    private func call(_ name: String, arguments rawArguments: [String: String]) throws -> String {
        // The catalogue validates — this function must not re-implement it, and originally did.
        // `tools/list` advertises an `inputSchema`; if the server does not enforce it then the schema
        // is decoration, and an advertised contract the implementation ignores is the exact class of
        // lie this codebase keeps finding. An independent verifier caught the consequence:
        // `limit=999`, `limit=0` and `pinned=yes` were all silently accepted, and a wrong-prefix id
        // came back as "no such tab" instead of "that is not an id".
        guard ToolCatalog.readOnly.contains(where: { $0.name == name }) else {
            throw ToolCallError.unknownTool(name)
        }
        let arguments: [String: String]
        switch ToolCatalog.validate(name, arguments: rawArguments) {
        case .success(let normalised): arguments = normalised
        case .failure(let error): throw error
        }

        guard let state = currentState() else { throw ToolCallError.stateUnavailable }

        // --- L0: authorize before anything happens ------------------------------------------------
        guard let capability = PolicyEngine.capability(forTool: name) else {
            // A tool with no declared capability would bypass the boundary entirely, so it is refused
            // rather than allowed — and the message points at the missing mapping, because that is
            // where the fault is, not with the caller.
            throw PolicyDenial.denied(
                missing: .readSidebar,
                reason: "\(name) declares no capability, so it cannot be authorized"
            )
        }
        guard let profileID = state.workspace.defaultProfileID else {
            throw ToolCallError.stateUnavailable
        }
        let grant = SessionGrant.readOnly(profileID: profileID, transport: grantedTransport)
        let request = PolicyRequest(
            tool: name,
            capability: capability,
            targetProfileID: arguments["profile_id"].map { EngineProfileID(rawValue: $0) }
        )

        // The request carries no page content and cannot: see `PolicyRequest`. A decision that could
        // read a page-written title would be influenceable by whatever the agent just read.
        switch policy.evaluate(request, grant: grant) {
        case .allow:
            break
        case .deny(let missing, let reason):
            audit(name, arguments, outcome: .denied)
            throw PolicyDenial.denied(missing: missing, reason: reason)
        case .requireConfirmation(let reason):
            // Nothing consumes this yet: no shipped tool is an irreversible verb, and L3 is its own
            // layer (§12). Refusing is the fail-closed reading; it becomes a prompt when the first
            // such verb exists.
            audit(name, arguments, outcome: .denied)
            throw PolicyDenial.confirmationRequired(reason: reason)
        }

        let result: ToolResult
        do {
            result = try dispatch(name, arguments: arguments, state: state)
        } catch {
            audit(name, arguments, outcome: .failed)
            throw error
        }
        audit(name, arguments, outcome: .allowed)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(data: try encoder.encode(result), encoding: .utf8) ?? "{}"
    }

    // MARK: Audit

    /// Appends one line. A failure here is logged and **not** thrown: losing an audit line is bad, but
    /// turning it into a failed tool call would make the log itself a way to break every call.
    private func audit(_ tool: String, _ arguments: [String: String], outcome: AuditEntry.Outcome) {
        let entry = AuditEntry(
            timestamp: Date(),
            transport: grantedTransport,
            tool: tool,
            argumentsDigest: AuditEntry.digest(tool: tool, arguments: arguments),
            targetIDs: targetIDs(in: arguments),
            outcome: outcome
        )
        do {
            try auditLog.record(entry)
        } catch {
            log("could not append to the audit log: \(error)")
        }
    }

    /// Ids only, and only ones the catalogue already validated. An id is app-assigned and
    /// prefix-checked at the boundary, so no page can author one — which is why ids are recorded
    /// verbatim while argument *values* are only ever digested.
    private func targetIDs(in arguments: [String: String]) -> [String] {
        arguments.filter { $0.key.hasSuffix("_id") }.values.sorted()
    }

    // MARK: Dispatch

    /// The catalogue → payload mapping. Split out of `call` so authorization and auditing bracket it
    /// exactly once, rather than being repeated per branch.
    private func dispatch(
        _ name: String,
        arguments: [String: String],
        state: AgentSurfaceState
    ) throws -> ToolResult {
        func windowID() throws -> WindowID? {
            guard let raw = arguments["window_id"] else { return nil }
            let id = WindowID(rawValue: raw)
            guard state.workspace.window(id) != nil else { throw ToolCallError.noSuchWindow(raw) }
            return id
        }

        let result: ToolResult
        switch name {
        case "list_windows":
            result = BrowserSnapshot.windows(state.workspace)
        case "list_spaces":
            result = BrowserSnapshot.spaces(state.workspace, windowID: try windowID())
        case "list_tabs":
            result = BrowserSnapshot.tabs(
                state.workspace,
                spaceID: arguments["space_id"].map { SpaceID(rawValue: $0) },
                pinned: arguments["pinned"].flatMap { $0 == "true" ? true : ($0 == "false" ? false : nil) },
                profileID: arguments["profile_id"].map { EngineProfileID(rawValue: $0) }
            )
        case "get_tab":
            guard let raw = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            guard let found = BrowserSnapshot.tab(state.workspace, itemID: SidebarItemID(rawValue: raw)) else {
                throw ToolCallError.noSuchTab(raw)
            }
            result = found
        case "get_active_context":
            result = BrowserSnapshot.activeContext(state.workspace, windowID: state.activeWindowID)
        case "list_profiles":
            result = BrowserSnapshot.profiles(state.workspace)
        case "search_history":
            result = BrowserSnapshot.history(
                state.history,
                query: arguments["query"],
                limit: Int(arguments["limit"] ?? "") ?? Self.defaultLimit
            )
        case "list_downloads":
            result = BrowserSnapshot.downloads(state.downloads, limit: Int(arguments["limit"] ?? "") ?? Self.defaultLimit)
        case "capabilities":
            result = BrowserSnapshot.capabilities()
        default:
            throw ToolCallError.unknownTool(name)
        }
        return result
    }

    /// Hops to the main actor for the model, from whichever queue asked.
    ///
    /// A `sync` hop on purpose: a reply must describe the state at the moment of the call, and
    /// there is nothing useful for a request/response protocol to do while it waits. The cost is
    /// that a wedged main thread wedges tool calls — which is the honest outcome, because the
    /// alternative is answering from state that is mid-mutation.
    private func currentState() -> AgentSurfaceState? {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { stateProvider() }
        }
        return DispatchQueue.main.sync { MainActor.assumeIsolated { stateProvider() } }
    }

    // MARK: Discovery

    private func chooseSocketPath() -> String {
        if let override = configuration.socketPath { return override }
        let preferred = configuration.supportDirectory
            .appendingPathComponent("agent.sock").path
        // `sockaddr_un.sun_path` is 104 bytes on Darwin, and a long user name can exceed it. The
        // listener throws rather than truncating — a truncated path would still bind, and would be
        // a *different* socket than the one the discovery file advertises.
        if preferred.utf8.count <= 100 { return preferred }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-\(getuid()).sock").path
    }

    private func publishDiscovery(supportDirectory: URL, waitForPort: Bool) {
        let port = waitForPort
            ? AgentSurfaceDiscovery.waitForDevToolsActivePort(cacheDirectory: supportDirectory)
            : nil

        // Which loopback family CEF bound is not reported to us, and it varies between runs — this
        // build answered on `127.0.0.1` while an earlier one bound IPv6. So the address is measured
        // rather than assumed: publishing `[::1]` when the listener is on IPv4 moves the guess one
        // field to the right, and the file then looks correct while leading a client to nothing.
        let address = port.flatMap { LoopbackProbe.reachableAddress(port: $0) }
        if let port, address == nil {
            log("CEF published port \(port) but nothing answered on loopback; recording it as unavailable")
        }

        let record = AgentSurfaceDiscovery(
            // A port of 0 means "no CDP endpoint". The address is then meaningless rather than a
            // hint, and the empty string says so — a client cannot accidentally build a plausible URL
            // out of it, which is the failure this record was created to prevent.
            cdpAddress: address?.rawValue ?? "",
            // Zero means "not available", which is honest. Publishing a port nothing answers on
            // would be a worse lie than publishing none.
            cdpPort: address == nil ? 0 : (port ?? 0),
            mcpSocketPath: socketPath,
            pid: getpid(),
            startedAt: Date()
        )
        do {
            try record.save(to: AgentSurfaceDiscovery.defaultURL())
        } catch {
            log("could not publish the discovery file: \(error)")
            return
        }
        log("agent surface listening on \(socketPath)"
            + (address.map { ", CDP reachable at \($0.rawValue):\(port ?? 0)" } ?? ", CDP not reachable on loopback"))
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("crab agent surface: \(message)\n".utf8))
    }
}
