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
    /// The workspace has no agent profile, so the session cannot be bound to one.
    ///
    /// Fail closed rather than fall back to the user's profile: a session with no profile of its own
    /// is a session that could reach the user's logged-in identity, which is the one thing locked
    /// decision 4 exists to prevent. The profile is created at launch, so this means "restart".
    case noAgentProfile
    /// A page read was attempted from the main thread, where it cannot complete: the read needs the
    /// main actor, and blocking the main actor while waiting for it is a deadlock by definition.
    /// Refused rather than attempted, because the alternative is a tool call that appears to hang.
    case readOnMainThread

    public var description: String {
        switch self {
        case .noSuchTab(let id): "No tab with id \(id). Call list_tabs to see the ids that exist."
        case .noSuchWindow(let id): "No window with id \(id). Call list_windows to see the ids that exist."
        case .unknownTool(let name):
            "No tool named \(name). Call tools/list to see what this session may do."
        case .stateUnavailable: "The browser has no state yet — it may still be starting."
        case .noAgentProfile:
            "This browser has no agent profile, so the session cannot be scoped to one. Restart it — the profile is created at launch."
        case .readOnMainThread:
            "Internal error: a page read cannot be performed on the main thread."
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
        case .unavailable(let field, let value):
            "\(field) is set to \(value), which this engine cannot report. Only the states it actually observes are available."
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
        /// Whether the **tier-2** loopback HTTP listener runs.
        ///
        /// Off by default, and that is the design rather than an oversight (§7): a bound port is a
        /// real increase in attack surface, and this project has the scar to prove the default
        /// matters — with a port published and discoverable, an uninvited local process read a
        /// logged-in session. Tier 1 needs no consent because its boundary is the process and the
        /// socket's `0600` permissions; tier 2 needs an explicit yes.
        public var agentHTTPEnabled: Bool
        /// A specific token, instead of minting one.
        ///
        /// Only tests and a developer driving the surface from a shell set this. Production mints a
        /// token and shows it once, because a token that arrives from the environment is a token in
        /// the environment — visible to anything that can read the process, and a worse credential
        /// than one that is only ever in memory.
        public var agentHTTPToken: String?
        /// A fixed agent-HTTP port. Zero asks the kernel for an ephemeral one, which is the default
        /// for the same reason the CDP port is ephemeral: a fixed port is "whoever gets there first".
        public var agentHTTPPort: UInt16

        public init(
            supportDirectory: URL,
            socketPath: String? = nil,
            waitForCDPPort: Bool = true,
            agentHTTPEnabled: Bool = false,
            agentHTTPToken: String? = nil,
            agentHTTPPort: UInt16 = 0
        ) {
            self.supportDirectory = supportDirectory
            self.socketPath = socketPath
            self.waitForCDPPort = waitForCDPPort
            self.agentHTTPEnabled = agentHTTPEnabled
            self.agentHTTPToken = agentHTTPToken
            self.agentHTTPPort = agentHTTPPort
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

    /// The open `GET /mcp` streams (`AGENT-SURFACE.md` §5). Held here rather than inside the HTTP
    /// server because the **routing** decision — which session may hear about which change — is a
    /// boundary decision and belongs with the boundary, not with the transport that carries it.
    private let events = AgentEventBroadcaster()

    /// §12's L4. Append-only, and digests rather than argument values, because argument values carry
    /// page-derived text back from an agent and an audit log is the wrong place to accumulate it.
    private var auditLog: AuditLog

    /// The live connection. The channel keeps itself alive while it is open (so a dropped reference
    /// can never silently kill a session), but the host tracks it as well: `isClientConnected` has to
    /// be truthful, and a kill switch needs something to close.
    private var clientChannel: UnixSocketChannel?

    /// The live sessions, keyed by the transport's id for each. It holds the one thing a call cannot
    /// rebuild from the model — what a person has approved **into this session** — so it is the single
    /// source of truth for a session's grant and for the activity list's session names.
    private let sessions = AgentSessionRegistry()

    /// The tier-1 connection's session id. Tier 1 serves one client at a time, so one id is enough;
    /// tier 2 gets its id from the HTTP transport, which owns several sessions at once.
    private var stdioSessionID: String?

    /// The app's picture of what agents are doing, and how an agent asks the person something
    /// (`AGENT-SURFACE.md` §8; the contract is `BaseKit/AgentActivity.swift`).
    ///
    /// **Weak, because the app owns the reporter and the surface must not extend its life.** A strong
    /// reference would mean the activity model outlives the window that shows it — the surface is a
    /// leaf (§9) and must be safe to keep running while the UI is gone. Nil is a normal state (a
    /// headless build, a test): reports are dropped, and a question that needs the person is answered
    /// `.cancelled` rather than blocking a connection on a card nobody can see.
    ///
    /// Set once, before the surface starts, by the composition root.
    public weak var activityReporter: (any AgentActivityReporting)?

    private let configuration: Configuration
    /// Reads the app's state, on the main actor. The tools run on the socket's queue while the
    /// model is main-actor state, so the two have to be bridged explicitly rather than raced.
    private let stateProvider: @MainActor () -> AgentSurfaceState?
    /// Performs the agent's mutations, on the main actor. Nil until the composition root hands the
    /// controller over; a tool that mutates with no performer is refused rather than silently doing
    /// nothing, because "the call succeeded and changed nothing" is the worst answer a mutating tool
    /// can give.
    private let actionPerformer: (any AgentActionPerforming)?
    /// Reads a *page*, on the main actor. The read counterpart of `actionPerformer`, and separate
    /// from `stateProvider` for the same reason: the state provider hands back a value that is
    /// already computed, while this one has to *ask the page* and wait.
    private let pageReader: (any AgentPageReading)?
    /// Acts on a *page* — clicks and typing, on the main actor. A sibling of `pageReader`, and separate
    /// from `actionPerformer` for the reason the seam itself is separate: a page action changes no browser
    /// state, so it does not belong on the menu's undoable path, and it has to *ask the page* where the
    /// element is before it can act.
    private let pageActor: (any AgentPageActing)?
    /// Waits for a navigation to settle, on the main actor. The third seam, and the one that makes an
    /// act loop possible for a client with **no event stream** (`AGENT-SURFACE.md` §5): the loopback
    /// port can be told a navigation finished, and stdio cannot be told anything.
    private let navigationObserver: (any AgentNavigationObserving)?
    private let identity: MCPServer.Identity
    private let queue = DispatchQueue(label: "crab.agent-surface")
    private var listener: UnixSocketListener?

    /// The socket path actually used, after the length fallback.
    public private(set) var socketPath: String = ""

    // MARK: Tier 2 — the loopback HTTP listener

    /// The tier-2 listener, when it is running. Nil is the normal state: it is off unless asked for.
    private var httpServer: LoopbackHTTPServer?

    /// Whether the agent HTTP listener is up. Read by the discovery file and by the chrome's
    /// indicator, which is why it is published rather than private: an unobservable listener is the
    /// thing §7 is written against.
    public private(set) var isAgentHTTPListening = false

    /// The port the agent HTTP listener bound, or `0`. Read back from the kernel, never assumed.
    public private(set) var agentHTTPPort: Int = 0

    /// The token for this run, held **in memory only**.
    ///
    /// Never written anywhere: §7 forbids persisting it, and the discovery file is world-readable.
    /// A caller (the settings overlay) shows it once and then has no way to read it again, which is
    /// the intended shape — "shown once" is not a nicety, it is what stops it accumulating on disk.
    public private(set) var mintedToken: AgentToken?

    /// Whether the listener is *meant* to be running, as distinct from whether it is. A bind can
    /// fail, and the two answers differ; the chrome shows both.
    public private(set) var isAgentHTTPEnabled = false

    /// Called whenever the tier-2 state changes — up, down, a token minted or revoked, a session
    /// opened or closed. The chrome subscribes, so its indicator is a fact rather than a guess.
    public var onStatusChange: (@Sendable () -> Void)?

    /// The listener's state as the chrome sees it.
    ///
    /// The *type* lives in `BaseKit` (`AgentHTTPStatusSnapshot`) rather than here, because the chrome
    /// cannot reach this module: `AGENT-SURFACE.md` §9 makes `AgentSurface` a leaf, and
    /// `AgentSurfaceControlling` is the seam that keeps it one.
    public var agentHTTPStatus: AgentHTTPStatusSnapshot {
        AgentHTTPStatusSnapshot(
            isEnabled: isAgentHTTPEnabled,
            isListening: isAgentHTTPListening,
            port: agentHTTPPort,
            sessionCount: liveAgentSessionCount,
            tokenHex: mintedToken?.hex
        )
    }

    /// Cached so a *re*-publish (the kill switch, a settings change) does not re-wait up to twenty
    /// seconds for a CDP port that was already resolved.
    private var resolvedCDPAddress: String = ""
    private var resolvedCDPPort: Int = 0
    private var hasResolvedCDP = false

    /// The moment this host came up. Recorded once because clients key reconnection on it, so a
    /// value that changed on every re-publish would look like a new process each time.
    private let startInstant = Date()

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
        stateProvider: @escaping @MainActor () -> AgentSurfaceState?,
        actionPerformer: (any AgentActionPerforming)? = nil,
        pageReader: (any AgentPageReading)? = nil,
        pageActor: (any AgentPageActing)? = nil,
        navigationObserver: (any AgentNavigationObserving)? = nil
    ) {
        self.configuration = configuration
        self.identity = identity
        self.stateProvider = stateProvider
        self.actionPerformer = actionPerformer
        self.pageReader = pageReader
        self.pageActor = pageActor
        self.navigationObserver = navigationObserver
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
            // Not fatal, and deliberately not an early `return`: tier 2 does not depend on tier 1,
            // and a socket that failed to bind must not silently take the port down with it. A
            // browser that cannot offer an agent surface is still a browser.
            log("agent surface unavailable: \(error)")
        }

        if configuration.agentHTTPEnabled {
            startAgentHTTP()
        }

        // Bound and accepting now; the discovery file — which may have to wait for CEF's port —
        // lands shortly after, off the launch path.
        publishDiscoveryAsync()
    }

    public func stop() {
        listener?.stop()
        listener = nil
        stopAgentHTTP()
    }

    // MARK: Tier 2 lifecycle

    /// Brings the loopback HTTP listener up. Idempotent: asking twice is a no-op, never a second bind.
    public func startAgentHTTP() {
        guard httpServer == nil else { return }
        // Enabled is set before the bind is even attempted, and that ordering is the point: "you
        // asked for it" and "it came up" are two different facts, and a bind failure must not look
        // like the setting reverting itself.
        isAgentHTTPEnabled = true

        // A supplied token is for tests and for a developer driving the surface from a shell, and it
        // is deliberately *not* the product path: a token from the environment is visible to anything
        // that can read the process. Production mints one and shows it once.
        let token = configuration.agentHTTPToken.map(AgentToken.init(hex:)) ?? AgentToken.mint()

        do {
            let server = try LoopbackHTTPServer(
                configuration: .init(token: token.hex, port: configuration.agentHTTPPort),
                identity: identity,
                // The events channel's fan-out. The host owns it so the *routing* rule (which profile
                // may hear what) stays here, with the rest of the boundary, and the transport only
                // carries frames (§6, §12.1).
                events: events,
                tools: ToolCatalog.all,
                call: { [weak self] name, arguments, sessionID in
                    // The *same* `call` the socket uses, including the same policy engine and the
                    // same audit log — only the recorded transport differs. §12.1 is explicit that
                    // authorization lives in the broker precisely so a second transport cannot
                    // arrive with a weaker one. The session id is the transport's, not the caller's:
                    // a tool argument can never name another session.
                    try self?.call(
                        name, arguments: arguments, transport: .http, sessionID: sessionID ?? ""
                    ) ?? "{}"
                }
            )
            // The indicator has to move when a session opens or closes, not only when the listener
            // starts: "2 clients connected" is exactly the kind of fact a person needs in order to
            // decide whether to hit the kill switch.
            server.onSessionsChanged = { [weak self] in self?.onStatusChange?() }
            // The same lifecycle the stdio connection reports, per HTTP session: opened when the
            // client names itself, ended however the session ends (DELETE, the idle reap, the kill
            // switch). Without this a tier-2 client would act invisibly, which is the state §8 exists
            // to end.
            server.onSessionInitialize = { [weak self] sessionID, clientName in
                self?.sessionDidInitialize(id: sessionID, name: clientName)
            }
            server.onSessionEnded = { [weak self] sessionID in
                self?.sessionDidEnd(id: sessionID)
            }
            try server.start()
            httpServer = server
            mintedToken = token
            agentHTTPPort = server.port
            isAgentHTTPListening = true
            log("agent HTTP listening on 127.0.0.1:\(server.port), bearer token required")
        } catch {
            log("agent HTTP listener unavailable: \(error)")
            httpServer = nil
            mintedToken = nil
            agentHTTPPort = 0
            isAgentHTTPListening = false
        }
        // Publish immediately, so the port is discoverable without waiting for CEF's file.
        republishDiscovery()
        onStatusChange?()
    }

    /// The kill switch (§7). Ends every live session, stops accepting, and revokes the token.
    ///
    /// Revocation is *forgetting*: the token was never written anywhere, so dropping the only
    /// reference to it is the entire revocation. A client still holding the string has a credential
    /// that matches nothing — which is a stronger guarantee than deleting a stored secret could be,
    /// because there is no stored secret to have been copied in the meantime.
    @discardableResult
    public func stopAgentHTTP() -> Int {
        isAgentHTTPEnabled = false
        guard let server = httpServer else {
            // Still republish: the state may have been "enabled but failed to bind", and a client
            // deserves a discovery file that says so rather than one that keeps hoping.
            isAgentHTTPListening = false
            agentHTTPPort = 0
            mintedToken = nil
            republishDiscovery()
            onStatusChange?()
            return 0
        }
        let ended = server.disconnectAllClients()
        server.stop()
        httpServer = nil
        mintedToken = nil
        isAgentHTTPListening = false
        agentHTTPPort = 0
        log("agent HTTP stopped; \(ended) session(s) ended")
        republishDiscovery()
        onStatusChange?()
        return ended
    }

    /// Ends every live HTTP session without stopping the listener. Returns how many were ended, so a
    /// UI can say "nothing was connected" instead of implying it disconnected something.
    @discardableResult
    public func disconnectAllAgentClients() -> Int {
        httpServer?.disconnectAllClients() ?? 0
    }

    public var liveAgentSessionCount: Int {
        httpServer?.liveSessionIDs.count ?? 0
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

        // One id for this connection, minted before the server exists so both the call path and the
        // handshake can carry it. It is the id every activity report and every approval is keyed by.
        let sessionID = AgentSessionRegistry.mintID()
        stdioSessionID = sessionID

        // A fresh server per connection: it holds no session state beyond the channel, so this
        // avoids inventing re-attach semantics for something that has nothing to re-attach.
        let server = MCPServer(identity: identity, tools: ToolCatalog.all) { [weak self] name, arguments in
            try self?.call(name, arguments: arguments, transport: .stdio, sessionID: sessionID) ?? "{}"
        }
        // The session becomes visible to the person at `initialize`, when the client's own name is
        // known — not at accept, when it would be a bare id with a guessed label.
        server.onInitialize = { [weak self] clientName in
            self?.sessionDidInitialize(id: sessionID, name: clientName)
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
        // Report the close before dropping the id: the activity list has to learn that the session is
        // gone, and a session that was never initialized is simply not in the registry, so this is a
        // no-op for a connection that never spoke MCP.
        if let sessionID = stdioSessionID {
            sessionDidEnd(id: sessionID)
        }
        stdioSessionID = nil
        server = nil
        clientChannel = nil
        isClientConnected = false
    }

    // MARK: Tool dispatch

    /// Handles one tool call: validate, report, authorize, dispatch, audit.
    ///
    /// `sessionID` is the transport's identity for the connection the call arrived on. It is **not a
    /// tool argument** — a caller cannot name it — and it is what the activity seam attributes a call
    /// to and what an approved `request_permission` is recorded against.
    ///
    /// Internal rather than private so the wiring is testable: the boundary's *arguments* (the grant,
    /// the resolved target) are already exposed for that reason, and the observation seam needs the
    /// same treatment — a reporter that is wired up but never called is the failure mode this file's
    /// tests exist to catch.
    func call(
        _ name: String,
        arguments rawArguments: [String: String],
        transport: SessionGrant.Transport,
        sessionID: String
    ) throws -> String {
        // The catalogue validates — this function must not re-implement it, and originally did.
        // `tools/list` advertises an `inputSchema`; if the server does not enforce it then the schema
        // is decoration, and an advertised contract the implementation ignores is the exact class of
        // lie this codebase keeps finding. An independent verifier caught the consequence:
        // `limit=999`, `limit=0` and `pinned=yes` were all silently accepted, and a wrong-prefix id
        // came back as "no such tab" instead of "that is not an id".
        guard ToolCatalog.all.contains(where: { $0.name == name }) else {
            throw ToolCallError.unknownTool(name)
        }
        let arguments: [String: String]
        switch ToolCatalog.validate(name, arguments: rawArguments) {
        case .success(let normalised): arguments = normalised
        case .failure(let error): throw error
        }

        guard let state = currentState() else { throw ToolCallError.stateUnavailable }

        // **The observation seam, exactly once per call.** A call that reaches the model is something
        // the person is entitled to see *while it runs* and *after it finishes*, so `begin` is
        // announced before the policy decision — a denial is an outcome the activity list must show,
        // not a call that never happened — and `end` on every path out. The same id is used for both
        // so a UI can replace the in-flight row with its finished one rather than guess which is which.
        //
        // A call that fails *before* this point — an unknown tool, an argument the catalogue refuses,
        // no state at all — is not an action the browser took, so it is not reported; the MCP error the
        // caller receives is its record. Reporting those would put "the agent tried to call a tool that
        // does not exist" in the same list as "the agent clicked Sign in", which is noise in the one
        // place a person goes to see what happened.
        let activityID = UUID()
        let targets = Self.targetItemIDs(in: arguments)
        reportBegin(tool: name, targetItemIDs: targets, sessionID: sessionID, id: activityID)

        do {
            let result = try perform(
                name,
                arguments: arguments,
                state: state,
                transport: transport,
                sessionID: sessionID
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let encoded = String(data: try encoder.encode(result), encoding: .utf8) ?? "{}"
            reportEnd(
                tool: name, targetItemIDs: targets, sessionID: sessionID,
                id: activityID, outcome: .allowed
            )
            return encoded
        } catch {
            reportEnd(
                tool: name, targetItemIDs: targets, sessionID: sessionID,
                id: activityID, outcome: Self.outcome(for: error)
            )
            throw error
        }
    }

    /// The half of a call the activity seam brackets: authorization, the person's confirmation,
    /// dispatch and the audit line.
    ///
    /// Split from ``call(_:arguments:transport:sessionID:)`` so the begin/end pair is written once
    /// rather than repeated on each of the four exits, and so "what a call does" stays readable next
    /// to "what the person is told about it".
    private func perform(
        _ name: String,
        arguments: [String: String],
        state: AgentSurfaceState,
        transport: SessionGrant.Transport,
        sessionID: String
    ) throws -> ToolResult {
        // --- L0: authorize before anything happens ------------------------------------------------
        guard let baseCapability = PolicyEngine.capability(forTool: name) else {
            // A tool with no declared capability would bypass the boundary entirely, so it is refused
            // rather than allowed — and the message points at the missing mapping, because that is
            // where the fault is, not with the caller.
            audit(name, arguments, outcome: .denied, transport: transport)
            throw PolicyDenial.denied(
                missing: .readSidebar,
                reason: "\(name) declares no capability, so it cannot be authorized"
            )
        }
        // The capability a **call** needs is not always the one its tool row names: any URL-carrying
        // verb that resolves to a `file:` destination needs `navigate:file` (`PolicyEngine`'s rule 6).
        // It is resolved *here*, before the request is built, and the resolved value is what the
        // request declares — otherwise rule 6 compares `act:tabs(own)` against `navigate:file` and
        // refuses the call as a capability mismatch, which is how the L3 branch below stayed
        // unreachable for a file navigation. The destination decides which authority is demanded; it
        // never weakens the decision, because the demand then runs through every rule as usual.
        let targetURL = arguments["url"].flatMap(URL.init(string:))
        let capability = PolicyEngine.requiredCapability(
            for: PolicyRequest(tool: name, capability: baseCapability, targetURL: targetURL)
        ) ?? baseCapability
        // **The posture change.** Until this milestone the grant was `readOnly`, which was true: every
        // tool only read. The acting verbs need `act:tabs(own)`, so the broker now mints an *acting*
        // grant, and that means a local agent that connects can change the browser. §12's L3 is for
        // the irreversible and this pass has none — close is *archive*, which is undoable — so the
        // capability is the only gate, and it is recorded here rather than arriving quietly.
        // `navigate:file` is deliberately **not** in the grant: a `file:` URL still resolves to a
        // denial, because reaching the local disk is a different decision from reaching the web.
        //
        // **Both of those fields were wrong, and the review found it.** The grant was built from
        // `defaultProfileID` — the *user's* profile, whose own doc says agent sessions must never
        // resolve to it (`Workspace.defaultProfileID`) — so L0's per-profile rule policed the wrong
        // profile; and `targetProfileID` was taken from the caller's `profile_id` argument alone, so
        // a call naming only a `tab_id` carried no profile at all and the rule never ran. The engine
        // was correct the whole time; the *wiring* was inverted, and `PolicyEngineTests` could not
        // see it because they build the grant themselves. See `SECURITY-REVIEW.md` SR-1.
        let baseGrant = try Self.sessionGrant(for: state, transport: transport)
        // A capability the person approved **into this session** is part of its grant from then on.
        // Merged here rather than kept as a second grant: `sessionGrant` stays the one place a grant
        // is *shaped*, and an approval only adds to the capabilities it already chose.
        let grant = SessionGrant(
            capabilities: baseGrant.capabilities.union(sessions.approvedCapabilities(for: sessionID)),
            profileID: baseGrant.profileID,
            transport: baseGrant.transport
        )
        let request = PolicyRequest(
            tool: name,
            capability: capability,
            targetProfileID: Self.targetProfile(arguments: arguments, state: state),
            // This field is not decoration, and leaving it nil was a real hole: `navigate`'s
            // requirement is **destination-derived**, so a `file:` target resolves to `navigate:file`
            // and is denied however the caller described itself. Without it the rule is unreachable —
            // a security rule that passes its own tests and protects nothing, which is the failure
            // mode this codebase keeps finding. `open_tab` carries a URL for the same reason:
            // opening a local file is the same reach as navigating to one.
            targetURL: targetURL
        )

        // The request carries no page content and cannot: see `PolicyRequest`. A decision that could
        // read a page-written title would be influenceable by whatever the agent just read.
        switch policy.evaluate(request, grant: grant) {
        case .allow:
            break
        case .deny(let missing, let reason):
            audit(name, arguments, outcome: .denied, transport: transport)
            throw PolicyDenial.denied(missing: missing, reason: reason)
        case .requireConfirmation(let reason):
            // **L3, consumed for the first time.** §12 puts these verbs behind a person's decision and
            // the engine has modelled that since the boundary landed — but nothing ever asked, so the
            // branch failed closed. It now asks, through the same blocking mechanism a page read uses,
            // and only an explicit `.approved` proceeds. Every other answer is the existing denial,
            // audited as denied: `.cancelled` is "no answer is coming", not consent.
            switch try askPerson(permission: capability, reason: reason, sessionID: sessionID) {
            case .approved:
                // Recorded so the approval outlives this call: the session's grant now holds the
                // capability, which is what `capabilities` reports and what a later call is judged
                // against. It is still recorded even though rule 4 will ask again for an L3 verb —
                // the grant must be truthful, and "held but still asked" is the L3 rule working.
                sessions.approve(capability, for: sessionID)
            case .answer, .denied, .cancelled:
                audit(name, arguments, outcome: .denied, transport: transport)
                throw PolicyDenial.confirmationRequired(reason: reason)
            }
        }

        let result: ToolResult
        do {
            result = try dispatch(
                name, arguments: arguments, state: state, as: grant, sessionID: sessionID
            )
        } catch {
            audit(name, arguments, outcome: .failed, transport: transport)
            throw error
        }
        audit(name, arguments, outcome: .allowed, transport: transport)
        return result
    }

    // MARK: Authorization inputs

    /// The grant a session runs under, bound to the **agent's** profile.
    ///
    /// Extracted from `call` so the binding is a thing a test can assert, rather than a line inside a
    /// method that only a running app reaches. That extraction is the fix for SR-1's *second* half:
    /// the bug was not that the engine was wrong (it was not) but that nothing tested the wiring, and
    /// a rule whose only witness is the code that gets it wrong is a rule that protects nothing.
    ///
    /// Fails closed with no agent profile rather than falling back to the user's: a session that could
    /// reach the user's logged-in identity is the one outcome locked decision 4 forbids.
    static func sessionGrant(
        for state: AgentSurfaceState,
        transport: SessionGrant.Transport
    ) throws -> SessionGrant {
        guard let agentProfileID = state.workspace.agentProfileID else {
            throw ToolCallError.noAgentProfile
        }
        return SessionGrant.acting(profileID: agentProfileID, transport: transport)
    }

    /// The profile a call targets, resolved from the **model** by the id it names.
    ///
    /// Before this, `targetProfileID` came from the caller's `profile_id` argument alone, so a call
    /// that named only a `tab_id` — which is every acting verb — carried no profile, L0's rule 3 was
    /// skipped, and the boundary rested entirely on the controller. The profile of a tab is a fact
    /// about the workspace, not something a caller asserts, so it is read from the workspace here:
    /// the most specific id wins (`tab_id` → its space → the space's profile; then `space_id`; then a
    /// literal `profile_id`). `nil` means "the session's own", which the engine evaluates.
    static func targetProfile(arguments: [String: String], state: AgentSurfaceState) -> EngineProfileID? {
        if let raw = arguments["tab_id"],
           let space = state.workspace.spaceContaining(item: SidebarItemID(rawValue: raw)) {
            return space.profileID
        }
        if let raw = arguments["space_id"],
           let space = state.workspace.space(SpaceID(rawValue: raw)) {
            return space.profileID
        }
        if let raw = arguments["profile_id"] {
            return EngineProfileID(rawValue: raw)
        }
        return nil
    }

    /// Whether a change may be published to the agent's session at all — **the routing rule**, at
    /// §6's boundary rather than in the fan-out.
    ///
    /// Extracted so it is a thing a test can assert, the same move `sessionGrant` and `targetProfile`
    /// needed: the boundary's *wiring* is where this codebase has twice now found protection that
    /// passed its own tests by never being reached. An event in the agent's own profile is published;
    /// anything else — the user's tabs, their spaces, their navigations — is dropped, because an agent
    /// that may not read the user's page title must not be told when it changes either. Fail closed:
    /// no agent profile means nothing to be scoped to, so nothing is published.
    static func shouldPublish(_ event: AgentEvent, state: AgentSurfaceState) -> Bool {
        guard let agentProfileID = state.workspace.agentProfileID else { return false }
        return event.profileID == agentProfileID
    }

    // MARK: Audit

    /// Appends one line. A failure here is logged and **not** thrown: losing an audit line is bad, but
    /// turning it into a failed tool call would make the log itself a way to break every call.
    private func audit(
        _ tool: String,
        _ arguments: [String: String],
        outcome: AuditEntry.Outcome,
        transport: SessionGrant.Transport
    ) {
        let entry = AuditEntry(
            timestamp: Date(),
            transport: transport,
            tool: tool,
            argumentsDigest: AuditEntry.digest(tool: tool, arguments: arguments),
            targetIDs: Self.targetIDs(in: arguments),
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
    private static func targetIDs(in arguments: [String: String]) -> [String] {
        arguments.filter { $0.key.hasSuffix("_id") }.values.sorted()
    }

    /// The same extraction, as the activity contract's `SidebarItemID`s.
    ///
    /// **One extraction for the activity list and the audit log, on purpose.** The person's "what did
    /// it touch" and the investigator's "what did it touch" must not be able to disagree, so this is
    /// ``targetIDs(in:)`` mapped rather than a second filter with its own idea of which keys count.
    /// The contract calls these tab ids and the extraction is by key suffix, so a call naming a
    /// `window_id` yields that id too; that is the audit log's existing rule, and changing it here
    /// would make the two records disagree about the same call.
    private static func targetItemIDs(in arguments: [String: String]) -> [SidebarItemID] {
        targetIDs(in: arguments).map { SidebarItemID(rawValue: $0) }
    }

    // MARK: Dispatch

    /// The catalogue → payload mapping. Split out of `call` so authorization and auditing bracket it
    /// exactly once, rather than being repeated per branch.
    /// The tool vocabulary for sidebar tiers, mapped to the model's.
    ///
    /// The tool says `favourites` and the model says `topApp`; the model's name is historical and the
    /// tool's is the one a caller can read. **Mapped in one place on purpose** — two spellings of the
    /// same tier, translated at two call sites, is how a `move_tab(to: "favourites")` ends up quietly
    /// meaning `pinned`.
    private static func tier(named raw: String) -> SidebarTier? {
        switch raw {
        case "favourites": .topApp
        case "pinned": .pinned
        case "unpinned": .unpinned
        default: nil
        }
    }

    private func dispatch(
        _ name: String,
        arguments: [String: String],
        state: AgentSurfaceState,
        as grant: SessionGrant,
        sessionID: String
    ) throws -> ToolResult {
        let profile = grant.profileID
        func windowID() throws -> WindowID? {
            guard let raw = arguments["window_id"] else { return nil }
            let id = WindowID(rawValue: raw)
            guard state.workspace.window(id) != nil else { throw ToolCallError.noSuchWindow(raw) }
            return id
        }

        let result: ToolResult
        switch name {
        case "list_windows":
            result = BrowserSnapshot.windows(state.workspace, as: profile)
        case "list_spaces":
            result = BrowserSnapshot.spaces(state.workspace, windowID: try windowID())
        case "list_tabs":
            result = BrowserSnapshot.tabs(
                state.workspace,
                spaceID: arguments["space_id"].map { SpaceID(rawValue: $0) },
                pinned: arguments["pinned"].flatMap { $0 == "true" ? true : ($0 == "false" ? false : nil) },
                // **Scoped to the agent's own profile unless one is named.** Enumerating the whole
                // browser would hand back the user's tab titles and URLs — page-authored, and the
                // read half of SR-2 — so "bound to one profile" has to mean the *default* view is the
                // agent's, not merely that a filter is available. Naming another profile is refused
                // upstream by the target-profile resolution plus L0 rule 3, so this default cannot be
                // widened from a call; a caller can only narrow it further.
                profileID: arguments["profile_id"].map { EngineProfileID(rawValue: $0) } ?? profile
            )
        case "get_tab":
            guard let raw = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            guard let found = BrowserSnapshot.tab(state.workspace, itemID: SidebarItemID(rawValue: raw)) else {
                throw ToolCallError.noSuchTab(raw)
            }
            result = found
        case "get_active_context":
            result = BrowserSnapshot.activeContext(state.workspace, windowID: state.activeWindowID, as: profile)
        case "list_profiles":
            result = BrowserSnapshot.profiles(state.workspace)
        case "search_history":
            // Scoped to the session's profile, which is the fix for SR-9: history is the one place a
            // session could still have read the person's data, because it is not a property of any tab.
            result = BrowserSnapshot.history(
                state.history,
                query: arguments["query"],
                limit: Int(arguments["limit"] ?? "") ?? Self.defaultLimit,
                profileID: profile
            )
        case "list_downloads":
            // Scoped to the session's profile (`SECURITY-REVIEW.md` SR-9's rule, applied to the other
            // product-wide store): the person's downloads carry page-authored fields, so a session
            // bound to its own profile must not be able to enumerate them.
            result = BrowserSnapshot.downloads(
                state.downloads,
                limit: Int(arguments["limit"] ?? "") ?? Self.defaultLimit,
                profileID: profile
            )
        case "capabilities":
            // Read from the grant this call already runs under, so the surface cannot advertise a
            // verb the boundary would refuse (nor hide one it would allow).
            result = BrowserSnapshot.capabilities(grant: grant)
        // MARK: The acting verbs
        //
        // The first tools that **change** the browser. Every one of them goes through `performAction`
        // to the same controller operations the menu uses (§2, "one registry, many surfaces"), so
        // nothing here reimplements a mutation and undo, persistence and the last-pane rule apply to
        // an agent's call exactly as they do to a person's keystroke.

        // MARK: The read verb
        //
        // The one tool whose answer is not already in the model. Everything else this file serves can
        // be projected from state it was handed; this one has to ask the page, which is why it is the
        // only case here that blocks (see `blockingMainActorRead`).

        case "get_page_text":
            guard let raw = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            // The catalogue validated the id's *shape*. Whether such a tab exists is a fact about the
            // world, and the reader is where that question belongs — it answers with `noSuchItem`,
            // which is the same distinction `get_tab` makes one tool over.
            let itemID = SidebarItemID(rawValue: raw)
            guard let maxBytes = arguments["limit"].flatMap(Int.init) else {
                throw ToolArgumentError.unknownValue("limit", arguments["limit"] ?? "(missing)")
            }
            let page = try readPageText(itemID: itemID, maxBytes: maxBytes)
            result = BrowserSnapshot.pageText(
                tool: "get_page_text",
                itemID: itemID,
                page: page,
                note: page.isTruncated
                    ? "Read the first \(maxBytes) bytes of this page; it had more."
                    : "Read the whole page."
            )

        case "get_distilled_dom":
            guard let raw = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            // Same shape as `get_page_text` one case above: the catalogue validated the id's *shape* and
            // normalised the node budget, and whether such a tab exists is the reader's question to
            // answer (`noSuchItem`), not this function's.
            let itemID = SidebarItemID(rawValue: raw)
            guard let maxNodes = arguments["max_nodes"].flatMap(Int.init) else {
                throw ToolArgumentError.unknownValue("max_nodes", arguments["max_nodes"] ?? "(missing)")
            }
            let page = try readDistilledDOM(itemID: itemID, maxNodes: maxNodes)
            result = BrowserSnapshot.distilledDOM(
                tool: "get_distilled_dom",
                itemID: itemID,
                page: page,
                note: page.isTruncated
                    ? "Read the first \(maxNodes) structural nodes of this page; it had more."
                    : "Read the whole page structure."
            )

        case "get_element_handles":
            guard let raw = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            // The same shape as the two reads above: the catalogue validated the id's *shape* and
            // normalised the handle budget, and whether such a tab exists is the reader's question to
            // answer (`noSuchItem`), not this function's.
            let itemID = SidebarItemID(rawValue: raw)
            guard let maxHandles = arguments["max_handles"].flatMap(Int.init) else {
                throw ToolArgumentError.unknownValue("max_handles", arguments["max_handles"] ?? "(missing)")
            }
            let page = try readElementHandles(itemID: itemID, maxHandles: maxHandles)
            // The stability limit is said here, in the note, and in the descriptor's summary — because it
            // is the one thing about this payload a caller can get wrong by assuming, and the failure (a
            // click at a stale handle) is worse than a missing field.
            let stability = "Handles are stable only while the page's DOM is unchanged — re-read after it re-renders."
            result = BrowserSnapshot.elementHandles(
                tool: "get_element_handles",
                itemID: itemID,
                page: page,
                note: page.isTruncated
                    ? "Read the first \(maxHandles) addressable elements of this page; it had more. \(stability)"
                    : "Read the whole addressable element list. \(stability)"
            )

        // MARK: The page-acting verbs
        //
        // These reach the *page* rather than the browser's model, so they need `act:page` and run through
        // the page-action seam. They return **evidence** — what was clicked or typed into and where — not a
        // boolean, because that is what makes a mis-click diagnosable.

        case "click":
            guard let raw = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            let itemID = SidebarItemID(rawValue: raw)
            guard let handle = arguments["handle"] else { throw ToolArgumentError.missing("handle") }
            guard let clickCount = arguments["click_count"].flatMap(Int.init) else {
                throw ToolArgumentError.unknownValue("click_count", arguments["click_count"] ?? "(missing)")
            }
            let click = try clickElement(itemID: itemID, handle: handle, clickCount: clickCount)
            result = BrowserSnapshot.pageClick(
                tool: "click",
                itemID: itemID,
                click: click,
                // The note is ours and carries nothing page-authored: what the page reported — the role and
                // the point — is in the data, where `provenance: pageContent` labels it.
                note: click.clickCount == 1
                    ? "Clicked the element. The result records the point the click was sent to."
                    : "Double-clicked the element. The result records the point the click was sent to."
            )

        case "type_text":
            guard let raw = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            let itemID = SidebarItemID(rawValue: raw)
            guard let handle = arguments["handle"] else { throw ToolArgumentError.missing("handle") }
            guard let text = arguments["text"] else { throw ToolArgumentError.missing("text") }
            let typing = try typeIntoElement(itemID: itemID, handle: handle, text: text)
            result = BrowserSnapshot.typeText(
                tool: "type_text",
                itemID: itemID,
                typing: typing,
                note: typing.characterCount == 1
                    ? "Typed 1 character."
                    : "Typed \(typing.characterCount) characters."
            )

        case "wait_for_navigation":
            guard let raw = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            // The catalogue validated the id's shape and normalised the timeout; whether the tab exists
            // is a fact about the world, and the observer is where that question belongs.
            let itemID = SidebarItemID(rawValue: raw)
            guard let timeoutMs = arguments["timeout_ms"].flatMap(Int.init) else {
                throw ToolArgumentError.unknownValue("timeout_ms", arguments["timeout_ms"] ?? "(missing)")
            }
            let observation = try waitForNavigation(itemID: itemID, timeout: .milliseconds(timeoutMs))
            result = BrowserSnapshot.navigationWait(itemID: itemID, observation: observation)

        case "wait_for_load_state":
            guard let raw = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            // The catalogue validated the id's shape and normalised the timeout; whether the tab exists is
            // the observer's question. The state is validated to the two the engine reports, so a `nil`
            // here would be the catalogue and this file disagreeing rather than a caller's mistake.
            let itemID = SidebarItemID(rawValue: raw)
            guard let state = arguments["state"].flatMap(AgentLoadState.init(rawValue:)) else {
                throw ToolArgumentError.unknownValue("state", arguments["state"] ?? "(missing)")
            }
            guard let timeoutMs = arguments["timeout_ms"].flatMap(Int.init) else {
                throw ToolArgumentError.unknownValue("timeout_ms", arguments["timeout_ms"] ?? "(missing)")
            }
            let observation = try waitForLoadState(itemID: itemID, state: state, timeout: .milliseconds(timeoutMs))
            result = BrowserSnapshot.loadStateWait(itemID: itemID, observation: observation)

        case "wait_for_selector":
            guard let raw = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            // The same shape as `wait_for_navigation`: the catalogue validated the id's *shape*, the
            // selector's non-emptiness and the timeout, and whether the tab exists — or has a page to ask —
            // is the observer's question (`noBrowser`).
            let itemID = SidebarItemID(rawValue: raw)
            guard let selector = arguments["selector"] else { throw ToolArgumentError.missing("selector") }
            guard let timeoutMs = arguments["timeout_ms"].flatMap(Int.init) else {
                throw ToolArgumentError.unknownValue("timeout_ms", arguments["timeout_ms"] ?? "(missing)")
            }
            let observation = try waitForSelector(itemID: itemID, selector: selector, timeout: .milliseconds(timeoutMs))
            result = BrowserSnapshot.selectorWait(itemID: itemID, observation: observation)

        case "open_tab":
            // A URL that will not parse is `validate`'s job to refuse; if one arrives it is treated as
            // a tab with no address rather than as an error, matching `cmd.newTab`.
            let openURL = arguments["url"].flatMap { URL(string: $0) }
            let space = arguments["space_id"].map { SpaceID(rawValue: $0) }
            let created = try performAction { try $0.agentOpenTab(url: openURL, spaceID: space) }
            // Tag it with the session that opened it. §8 reclaims a session's tabs when it ends, and
            // that needs the attribution recorded at birth rather than guessed at close time.
            try performAction { $0.agentAttributeTab(created, toSession: sessionID) }
            result = BrowserSnapshot.action("open_tab", itemID: created, url: openURL, note: "Opened a tab.")

        case "navigate":
            guard let id = arguments["tab_id"], let rawURL = arguments["url"], let url = URL(string: rawURL) else {
                throw ToolCallError.noSuchTab(arguments["tab_id"] ?? "(missing)")
            }
            try performAction { try $0.agentNavigate(itemID: SidebarItemID(rawValue: id), to: url) }
            result = BrowserSnapshot.action(
                "navigate", itemID: SidebarItemID(rawValue: id), url: url, note: "Navigating."
            )

        case "close_tab":
            guard let id = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            try performAction { try $0.agentCloseTab(itemID: SidebarItemID(rawValue: id)) }
            result = BrowserSnapshot.action(
                "close_tab", itemID: SidebarItemID(rawValue: id),
                note: "Archived, not deleted — this is undoable."
            )

        case "pin_tab":
            guard let id = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            guard let pinned = arguments["pinned"].flatMap({ $0 == "true" ? true : ($0 == "false" ? false : nil) }) else {
                throw ToolArgumentError.unknownValue("pinned", arguments["pinned"] ?? "(missing)")
            }
            try performAction { try $0.agentSetPinned(itemID: SidebarItemID(rawValue: id), pinned: pinned) }
            result = BrowserSnapshot.action(
                "pin_tab", itemID: SidebarItemID(rawValue: id), pinned: pinned,
                note: pinned ? "Pinned." : "Unpinned."
            )

        case "move_tab":
            guard let id = arguments["tab_id"] else { throw ToolCallError.noSuchTab("(missing)") }
            guard let rawTier = arguments["to"], let tier = Self.tier(named: rawTier) else {
                throw ToolArgumentError.unknownValue("to", arguments["to"] ?? "(missing)")
            }
            try performAction { try $0.agentMoveTab(itemID: SidebarItemID(rawValue: id), to: tier) }
            // The note uses the *tool's* word, not the model's: a live check showed "Moved to the
            // topApp tier", which is `SidebarTier`'s historical spelling leaking into a caller-facing
            // string. The caller asked for `favourites`; telling it `topApp` invites a bug in a client.
            result = BrowserSnapshot.action(
                "move_tab", itemID: SidebarItemID(rawValue: id), tier: tier,
                note: "Moved to the \(rawTier) group."
            )

        // MARK: The conversation verbs
        //
        // §8's other direction: the agent asks the person, and the call **blocks** until they answer
        // in the browser. The blocking is the same mechanism a page read uses — this connection's
        // thread waits on the main actor — so there is one concurrency model in this file, not two.

        case "ask_user":
            guard let question = arguments["question"] else { throw ToolArgumentError.missing("question") }
            let options = try Self.decodeOptions(arguments["options"])
            let reply = try askPerson(
                AgentRequest(
                    kind: .question,
                    prompt: question,
                    options: options,
                    sessionID: sessionID
                )
            )
            // An answer is returned verbatim: it is the person's words, and this surface has no
            // business rewriting them. Anything that is not an answer means no answer arrived, which
            // the caller is told explicitly (`cancelled`) rather than as an empty string it might
            // mistake for consent to proceed.
            if case .answer(let text) = reply {
                result = ToolResult(
                    tool: "ask_user",
                    provenance: .appState,
                    data: Self.encode(AskUserPayload(answer: text, isCancelled: false)),
                    note: "The person's answer, verbatim."
                )
            } else {
                result = ToolResult(
                    tool: "ask_user",
                    provenance: .appState,
                    data: Self.encode(AskUserPayload(answer: nil, isCancelled: true)),
                    note: "No answer is coming: the person dismissed the request or the session ended."
                )
            }

        case "request_permission":
            guard
                let rawCapability = arguments["capability"],
                let capability = SessionGrant.Capability(rawValue: rawCapability)
            else {
                throw ToolArgumentError.unknownValue(
                    "capability", arguments["capability"] ?? "(missing)"
                )
            }
            let reason = arguments["reason"]
            let reply = try askPerson(
                AgentRequest(
                    kind: .permission,
                    // `prompt` is the reason for a permission, by the contract's own doc: the person
                    // reads *why* before deciding. When the agent gave no reason, say what it is
                    // asking for in our own words rather than showing an empty card.
                    prompt: reason ?? "This session is asking to be allowed '\(capability.rawValue)'.",
                    capability: capability.rawValue,
                    reason: reason,
                    sessionID: sessionID
                )
            )
            let approved: Bool
            if case .approved = reply {
                // The same recording `requireConfirmation` does: an approval is a fact about the
                // session, so it outlives the call that asked for it.
                sessions.approve(capability, for: sessionID)
                approved = true
            } else {
                approved = false
            }
            result = ToolResult(
                tool: "request_permission",
                provenance: .appState,
                data: Self.encode(PermissionPayload(approved: approved)),
                note: approved
                    ? "The person approved '\(capability.rawValue)'; it is on this session's grant now."
                    : "The person did not approve '\(capability.rawValue)'; the grant is unchanged."
            )

        case "report_activity":
            guard let status = arguments["status"] else { throw ToolArgumentError.missing("status") }
            reportStatus(status, sessionID: sessionID)
            result = ToolResult(
                tool: "report_activity",
                provenance: .appState,
                data: "{}",
                note: "Recorded as the agent's own claim about what it is doing."
            )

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

    /// How long a page read may take before it is reported as "did not answer".
    ///
    /// Generous, and deliberately so: the round trip is entirely local (the page calls a Swift
    /// function in this process), so a loaded page answers in milliseconds — but a page that is still
    /// *loading* has no bridge shim yet, and the read can only be distinguished from a slow one by
    /// waiting. Five seconds is long past any honest local round trip and short enough that a tool call
    /// is still a tool call rather than a hang.
    private static let pageReadTimeout: Duration = .seconds(5)

    /// Reads a page, blocking this connection's thread until the page answers or the timeout fires.
    private func readPageText(itemID: SidebarItemID, maxBytes: Int) throws -> AgentPageText {
        guard let pageReader else { throw ToolCallError.stateUnavailable }
        return try blockingMainActorRead {
            try await pageReader.agentPageText(
                itemID: itemID,
                maxBytes: maxBytes,
                timeout: Self.pageReadTimeout
            )
        }
    }

    /// Reads a page's structure, blocking this connection's thread until the page answers or the timeout
    /// fires. The same shape and the same reasoning as ``readPageText(itemID:maxBytes:)``; the only
    /// difference is the bound, which is a node count rather than a byte budget.
    private func readDistilledDOM(itemID: SidebarItemID, maxNodes: Int) throws -> AgentDistilledPage {
        guard let pageReader else { throw ToolCallError.stateUnavailable }
        return try blockingMainActorRead {
            try await pageReader.agentDistilledPage(
                itemID: itemID,
                maxNodes: maxNodes,
                timeout: Self.pageReadTimeout
            )
        }
    }

    /// Reads a page's addressable elements, blocking this connection's thread until the page answers or
    /// the timeout fires. The same shape and the same reasoning as ``readDistilledDOM(itemID:maxNodes:)``;
    /// the only difference is the bound, which counts elements rather than structural nodes.
    private func readElementHandles(itemID: SidebarItemID, maxHandles: Int) throws -> AgentPageElements {
        guard let pageReader else { throw ToolCallError.stateUnavailable }
        return try blockingMainActorRead {
            try await pageReader.agentPageElements(
                itemID: itemID,
                maxHandles: maxHandles,
                timeout: Self.pageReadTimeout
            )
        }
    }

    /// Clicks a page element, blocking this connection's thread until the page reports where the element
    /// is — or the budget fires. The same shape and the same reasoning as the reads above: the action has to
    /// *ask the page* for the element's current box before it can act, and the synchronous call path waits
    /// in the one place that was already waiting.
    private func clickElement(itemID: SidebarItemID, handle: String, clickCount: Int) throws -> AgentPageClick {
        guard let pageActor else { throw ToolCallError.stateUnavailable }
        return try blockingMainActorRead {
            try await pageActor.agentClick(itemID: itemID, handle: handle, clickCount: clickCount)
        }
    }

    /// Types into a page element, blocking this connection's thread while the element's box is re-derived
    /// and the key events are sent. The same shape and reasoning as ``clickElement(itemID:handle:clickCount:)``.
    private func typeIntoElement(itemID: SidebarItemID, handle: String, text: String) throws -> AgentPageTyping {
        guard let pageActor else { throw ToolCallError.stateUnavailable }
        return try blockingMainActorRead {
            try await pageActor.agentTypeText(itemID: itemID, handle: handle, text: text)
        }
    }

    /// Waits for a navigation, blocking this connection's thread until the tab settles or the budget
    /// fires. The client chose the budget (`timeout_ms`), and a budget reached is an *observation*
    /// (`timed_out` on the result), never an error — §5 again: return evidence, not a boolean.
    private func waitForNavigation(itemID: SidebarItemID, timeout: Duration) throws -> NavigationObservation {
        guard let navigationObserver else { throw ToolCallError.stateUnavailable }
        return try blockingMainActorRead {
            try await navigationObserver.agentWaitForNavigation(itemID: itemID, timeout: timeout)
        }
    }

    /// Waits for a load state, blocking this connection's thread until the tab is in the requested state or
    /// the budget fires. The same shape and reasoning as ``waitForNavigation(itemID:timeout:)``: the client
    /// chose the budget, and a budget reached is an *observation* (`timedOut`), never an error.
    private func waitForLoadState(
        itemID: SidebarItemID,
        state: AgentLoadState,
        timeout: Duration
    ) throws -> LoadStateObservation {
        guard let navigationObserver else { throw ToolCallError.stateUnavailable }
        return try blockingMainActorRead {
            try await navigationObserver.agentWaitForLoadState(itemID: itemID, state: state, timeout: timeout)
        }
    }

    /// Waits for a selector to match an addressable element, blocking this connection's thread until it does
    /// or the budget fires. The same shape and reasoning as ``waitForNavigation(itemID:timeout:)`` — the wait
    /// itself lives in the controller, because polling the page is the controller's business and this file
    /// only owns the blocking hop.
    private func waitForSelector(
        itemID: SidebarItemID,
        selector: String,
        timeout: Duration
    ) throws -> SelectorObservation {
        guard let navigationObserver else { throw ToolCallError.stateUnavailable }
        return try blockingMainActorRead {
            try await navigationObserver.agentWaitForSelector(itemID: itemID, selector: selector, timeout: timeout)
        }
    }

    /// Runs a main-actor read to completion for a synchronous caller.
    ///
    /// **The one place this file blocks a thread on purpose**, and the reasoning is worth stating
    /// because the obvious alternative was worse. The tool call path is synchronous by construction —
    /// `MCPServer`'s own doc says "one channel, one thread, in order", and MCP clients match responses
    /// *positionally*, so a reordered response desynchronises a session permanently. Making the
    /// handler async would mean either two call paths that can drift or a reordering hazard inside the
    /// leaf, in exchange for the two verbs that genuinely wait. A page read and a navigation wait are
    /// both asynchronous by nature, so *something* has to wait; the only question is where. Waiting here
    /// preserves every ordering guarantee by construction, and it waits in the place that was already
    /// waiting — this file already blocks this same thread to reach the main actor in `currentState` and
    /// `performAction`.
    ///
    /// It cannot run on the main thread, and **refuses rather than deadlocking**: the work needs the
    /// main actor, and blocking the main actor while waiting for it is a deadlock by definition. In
    /// production this is reached from a socket or HTTP connection thread; a main-thread call would be
    /// a programming error, so it is reported as one instead of appearing to hang.
    private func blockingMainActorRead<T: Sendable>(
        _ body: @escaping @MainActor () async throws -> T
    ) throws -> T {
        guard !Thread.isMainThread else { throw ToolCallError.readOnMainThread }

        let semaphore = DispatchSemaphore(value: 0)
        let box = OneShotResult<T>()
        // `sync` to *start* it on the main actor (the same hop the rest of this file makes, and the
        // reason no `Sendable` requirement is needed on `body` — it is called inside the isolated
        // region, not sent across a boundary), then wait for the asynchronous part to finish.
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                Task { @MainActor in
                    do {
                        box.value = .success(try await body())
                    } catch {
                        box.value = .failure(error)
                    }
                    semaphore.signal()
                }
            }
        }

        semaphore.wait()
        guard let result = box.value else {
            // Unreachable: the signal happens after the store, so a woken waiter always sees a value.
            // Reported rather than force-unwrapped, because a trap in a tool call is a worse failure
            // than a tool call that says it failed.
            throw ToolCallError.stateUnavailable
        }
        return try result.get()
    }

    /// Hops to the main actor to *change* something, from whichever queue asked.
    ///
    /// A `sync` hop, for the same reason `currentState` uses one: the result has to describe the state
    /// at the moment of the call, and a request/response protocol has nothing useful to do while it
    /// waits. The cost is the honest one — a wedged main thread wedges tool calls.
    private func performAction<T: Sendable>(_ body: @MainActor (any AgentActionPerforming) throws -> T) throws -> T {
        guard let actionPerformer else { throw ToolCallError.stateUnavailable }
        if Thread.isMainThread {
            return try MainActor.assumeIsolated { try body(actionPerformer) }
        }
        return try DispatchQueue.main.sync { try MainActor.assumeIsolated { try body(actionPerformer) } }
    }

    // MARK: Activity reporting and the person's answers

    /// How long a person has to answer a question or a permission before the surface reports that no
    /// answer is coming.
    ///
    /// Five minutes: long enough for someone who stepped away to come back, short enough that an
    /// agent's process is never parked indefinitely on a card that was missed. A timeout is reported
    /// as `.cancelled` — the contract's word for "no answer is coming" — never as a silent hang and
    /// never as consent.
    private static let userRequestTimeoutMs = 300_000

    /// How many audit lines are replayed as history when a session connects. A window, not the whole
    /// log: the list is a *view* for a person, and the file remains the complete record.
    private static let historyLimit = 50

    /// A session became nameable, at `initialize`. Opens it for the person and replays recent history.
    ///
    /// Opened here rather than at `accept` because this is the first moment the client has a name: a
    /// session the person cannot name is a session the activity list cannot usefully show, and the
    /// contract has no "rename" call — so the alternative would be announcing it twice for one id.
    private func sessionDidInitialize(id: String, name: String?) {
        guard let state = currentState(), let profileID = state.workspace.agentProfileID else {
            // No agent profile means the surface cannot serve this session at all; reporting one would
            // put a session in the list that can do nothing. Fail closed, exactly as the grant does.
            return
        }
        let resolvedName = name ?? "Agent"
        let startedAt = Date()
        guard sessions.open(id: id, name: resolvedName, profileID: profileID, startedAt: startedAt) else {
            return
        }
        let info = AgentSessionInfo(
            id: id, name: resolvedName, profileID: profileID, startedAt: startedAt
        )
        report { $0.agentDidOpenSession(info) }

        // History is replayed once, at connect, from the durable log, so a surface opened mid-life is
        // not empty. Read from disk rather than from the in-memory ring: `record` mutates that ring
        // from other threads, and a replay is exactly the read that must not race a write.
        let history = AuditLog.load(from: auditLog.fileURL)
            .recent(limit: Self.historyLimit)
            .map { Self.activityEntry(from: $0) }
        report { $0.agentDidLoadHistory(history) }
    }

    /// A session ended, however it ended: a disconnect, `DELETE`, the idle reap, or the kill switch.
    private func sessionDidEnd(id: String) {
        guard sessions.close(id: id) != nil else { return }
        // Reclaim the tabs this session opened before announcing the close, through the same close
        // path a person uses — archived and undoable, not destroyed. `try?` because a host with no
        // performer (a test, or a surface with no window) has nothing to reclaim.
        try? performAction { $0.agentReclaimTabs(sessionID: id) }
        report { $0.agentDidCloseSession(id: id) }
    }

    /// A replayed audit line as the activity list shows it.
    ///
    /// The audit log records the **transport**, not a session id — it was written before sessions were
    /// tracked — so a replayed entry carries `""` rather than borrowing the loading session's id. An id
    /// it never had would attribute an old action to a session that did not do it, which is the one
    /// thing an activity list must not do.
    private static func activityEntry(from entry: AuditEntry) -> AgentActivityEntry {
        AgentActivityEntry(
            at: entry.timestamp,
            tool: entry.tool,
            targetItemIDs: entry.targetIDs.map { SidebarItemID(rawValue: $0) },
            sessionID: "",
            outcome: AgentActivityOutcome(rawValue: entry.outcome.rawValue) ?? .failed
        )
    }

    /// What a failed call becomes in the activity list.
    ///
    /// A policy denial — including `confirmationRequired` — is `.denied`, not `.failed`: the browser
    /// refused on purpose, and §5's rule that "blocked must not look like failed" applies to the
    /// person's list as much as to an agent's tool result.
    private static func outcome(for error: Error) -> AgentActivityOutcome {
        error is PolicyDenial ? .denied : .failed
    }

    private func reportBegin(tool: String, targetItemIDs: [SidebarItemID], sessionID: String, id: UUID) {
        report { reporter in
            reporter.agentDidBegin(
                AgentInFlightAction(
                    id: id, tool: tool, targetItemIDs: targetItemIDs, sessionID: sessionID
                )
            )
        }
    }

    private func reportEnd(
        tool: String,
        targetItemIDs: [SidebarItemID],
        sessionID: String,
        id: UUID,
        outcome: AgentActivityOutcome
    ) {
        report { reporter in
            reporter.agentDidEnd(
                AgentActivityEntry(
                    id: id, at: Date(), tool: tool, targetItemIDs: targetItemIDs,
                    sessionID: sessionID, outcome: outcome
                )
            )
        }
    }

    private func reportStatus(_ text: String, sessionID: String) {
        report { reporter in
            reporter.agentDidReportStatus(AgentStatusUpdate(sessionID: sessionID, text: text))
        }
    }

    /// Runs one reporting method on the main actor, from whichever queue asked.
    ///
    /// `sync` rather than `async`, for a reason the person can see: an activity entry must be in the
    /// list *before* the tool result leaves, or the list can show "ended" before "began" and the next
    /// call can overtake the last one's report. The hop blocks this connection's thread for one short
    /// main-actor method — never the main actor itself — and this thread is already the one that waits
    /// (`currentState`, `performAction`, `blockingMainActorRead`). A nil reporter is the normal headless
    /// case, so it is checked before hopping rather than after.
    private func report(_ body: @escaping @Sendable @MainActor (any AgentActivityReporting) -> Void) {
        guard activityReporter != nil else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { [weak self] in
                guard let reporter = self?.activityReporter else { return }
                body(reporter)
            }
        } else {
            DispatchQueue.main.sync { [weak self] in
                MainActor.assumeIsolated {
                    guard let reporter = self?.activityReporter else { return }
                    body(reporter)
                }
            }
        }
    }

    /// Blocks this connection's thread on the person's answer, or on the timeout.
    ///
    /// The same shape as ``blockingMainActorRead`` — semaphore plus a main-actor hop, refused on the
    /// main thread — because a second concurrency model in one file is a second set of failure modes.
    /// The one difference is the timeout: a page read has a page that will answer or not, while a
    /// question has a *person* who may have walked away, so the wait has to end on its own.
    ///
    /// After a timeout the `Task` calling the reporter is left parked: the reporter owns the
    /// continuation and the contract has no way to withdraw a card. A later answer is written into a
    /// box nobody reads and discarded — which is why the agent has already been told "no answer is
    /// coming" instead of the call waiting for one.
    private func blockingMainActorRequest(
        timeoutMs: Int,
        _ body: @escaping @MainActor () async -> AgentRequestReply
    ) throws -> AgentRequestReply {
        guard !Thread.isMainThread else { throw ToolCallError.readOnMainThread }

        let semaphore = DispatchSemaphore(value: 0)
        let box = OneShotResult<AgentRequestReply>()
        _ = DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                Task { @MainActor in
                    let reply = await body()
                    box.value = .success(reply)
                    semaphore.signal()
                }
            }
        }

        if semaphore.wait(timeout: .now() + .milliseconds(timeoutMs)) == .timedOut {
            return .cancelled
        }
        guard let result = box.value else { return .cancelled }
        return (try? result.get()) ?? .cancelled
    }

    /// Asks the person, and returns their answer. With no reporter there is nobody to ask, and
    /// `.cancelled` is the honest answer — never a fabricated approval and never a blocked connection
    /// waiting on a card that does not exist.
    private func askPerson(_ request: AgentRequest) throws -> AgentRequestReply {
        guard let reporter = activityReporter else { return .cancelled }
        return try blockingMainActorRequest(timeoutMs: Self.userRequestTimeoutMs) {
            await reporter.agentRequests(request)
        }
    }

    /// The permission request `requireConfirmation` raises. `prompt` carries the reason, which is what
    /// the contract says a permission's prompt *is*; `reason` repeats it because that is the field the
    /// UI shows beside the approve/deny controls.
    private func askPerson(
        permission capability: SessionGrant.Capability,
        reason: String,
        sessionID: String
    ) throws -> AgentRequestReply {
        try askPerson(
            AgentRequest(
                kind: .permission,
                prompt: reason,
                capability: capability.rawValue,
                reason: reason,
                sessionID: sessionID
            )
        )
    }

    /// `ask_user`'s `options`, from the string the catalogue validated.
    ///
    /// The catalogue checked that it parses as an array of strings, so a failure here is the two layers
    /// disagreeing rather than a caller's mistake; it is reported as a bad value rather than silently
    /// treated as "no options", because a question that quietly loses its choices is worse than one
    /// that says it could not read them.
    private static func decodeOptions(_ raw: String?) throws -> [String] {
        guard let raw else { return [] }
        guard
            let data = raw.data(using: .utf8),
            let parsed = try? JSONSerialization.jsonObject(with: data),
            let options = parsed as? [String]
        else {
            throw ToolArgumentError.unknownValue("options", raw)
        }
        return options
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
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

    /// Resolves the CDP port once, then publishes.
    ///
    /// The wait happens **only for the first publish** and only on the publish queue: waiting on a
    /// file another process writes must never hold up the window appearing. Later publishes — the
    /// kill switch, a settings change — reuse the cached answer rather than re-waiting twenty
    /// seconds for a fact that cannot have changed.
    private func publishDiscoveryAsync() {
        let directory = configuration.supportDirectory
        let shouldWait = configuration.waitForCDPPort
        publishQueue.async { [weak self] in
            guard let self else { return }
            self.resolveCDPIfNeeded(supportDirectory: directory, waitForPort: shouldWait)
            self.writeDiscoveryFile()
        }
    }

    /// Rewrites the discovery file from cached facts.
    ///
    /// This exists because the file is a client's *map*, and a map that still shows a door the kill
    /// switch has closed is worse than no map: it sends a client to a port that answers nothing, and
    /// the client cannot tell that from a browser that has died. `agentHTTPListening` is the field
    /// that makes the distinction sayable.
    private func republishDiscovery() {
        publishQueue.async { [weak self] in
            self?.writeDiscoveryFile()
        }
    }

    /// Which loopback family CEF bound is not reported to us, and it varies between runs — this build
    /// answered on `127.0.0.1` while an earlier one bound IPv6. So the address is measured rather than
    /// assumed: publishing `[::1]` when the listener is on IPv4 moves the guess one field to the
    /// right, and the file then looks correct while leading a client to nothing.
    private func resolveCDPIfNeeded(supportDirectory: URL, waitForPort: Bool) {
        guard !hasResolvedCDP else { return }
        hasResolvedCDP = true
        guard waitForPort else { return }

        let port = AgentSurfaceDiscovery.waitForDevToolsActivePort(cacheDirectory: supportDirectory)
        let address = port.flatMap { LoopbackProbe.reachableAddress(port: $0) }
        if let port, address == nil {
            log("CEF published port \(port) but nothing answered on loopback; recording it as unavailable")
        }
        // A port of 0 means "no CDP endpoint". The address is then meaningless rather than a hint,
        // and the empty string says so — a client cannot accidentally build a plausible URL out of
        // it, which is the failure this record was created to prevent.
        resolvedCDPAddress = address?.rawValue ?? ""
        resolvedCDPPort = address == nil ? 0 : (port ?? 0)
    }

    private func writeDiscoveryFile() {
        let record = AgentSurfaceDiscovery(
            cdpAddress: resolvedCDPAddress,
            // Zero means "not available", which is honest. Publishing a port nothing answers on
            // would be a worse lie than publishing none.
            cdpPort: resolvedCDPPort,
            mcpSocketPath: socketPath,
            // Only ever loopback: a non-loopback bind is refused outright (§4 S7), so the address is
            // a fact about the design rather than something to discover.
            agentHTTPAddress: isAgentHTTPListening ? "127.0.0.1" : "",
            agentHTTPPort: agentHTTPPort,
            agentHTTPListening: isAgentHTTPListening,
            pid: getpid(),
            // Stable across re-publishes: clients key reconnection on `pid` and this instant, so a
            // value that drifted on every write would look like a new process every time.
            startedAt: startInstant
        )
        do {
            // Written where the host was *told* to write, not to a global default. The socket, the
            // audit log and the discovery file must all follow the same configured directory — with
            // `CRAB_SUPPORT_DIR` set, a discovery file in the real directory would advertise a
            // scratch socket and send a client to nothing.
            try record.save(
                to: configuration.supportDirectory.appendingPathComponent(AgentSurfaceDiscovery.fileName)
            )
        } catch {
            log("could not publish the discovery file: \(error)")
            return
        }
        log("agent surface listening on \(socketPath)"
            + (resolvedCDPPort == 0
                ? ", CDP not reachable on loopback"
                : ", CDP reachable at \(resolvedCDPAddress):\(resolvedCDPPort)")
            + (isAgentHTTPListening ? ", agent HTTP on 127.0.0.1:\(agentHTTPPort)" : ", agent HTTP off"))
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("crab agent surface: \(message)\n".utf8))
    }
}

/// A value written on one thread and read on another, exactly once.
///
/// `@unchecked Sendable` with no lock of its own, because the semaphore *is* the synchronisation: the
/// writer stores and then signals, and the reader reads only after being woken. That is a
/// happens-before edge, which is what makes this sound rather than lucky — and adding a lock would
/// describe a relationship that is already exactly one write followed by one read.
private final class OneShotResult<T: Sendable>: @unchecked Sendable {
    var value: Result<T, Error>?
}

// MARK: - Conversation payloads

/// `ask_user`'s result: the answer, or an explicit "no answer is coming".
///
/// The cancelled shape is `{"answer": null, "cancelled": true}` and the answered one is
/// `{"answer": "<text>"}`. That asymmetry is deliberate and is why this encodes itself: a cancelled
/// question must say `answer` is *null* rather than omit it, because a missing key reads as "this
/// shape has no answer field" instead of "there was no answer"; and an answered question must not
/// carry `"cancelled": false`, which would invite a caller to branch on a field that is only
/// meaningful in the negative case.
private struct AskUserPayload: Encodable {
    var answer: String?
    var isCancelled: Bool

    private enum CodingKeys: String, CodingKey { case answer, cancelled }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let answer {
            try container.encode(answer, forKey: .answer)
        } else {
            try container.encodeNil(forKey: .answer)
        }
        if isCancelled {
            try container.encode(true, forKey: .cancelled)
        }
    }
}

/// `request_permission`'s result. One boolean, because "denied" and "no answer" are the same thing to
/// a caller that must not proceed either way — the reason they differ is for the person, not the agent.
private struct PermissionPayload: Encodable {
    var approved: Bool
}

// MARK: - AgentEventReporting

/// The controller announces browser-level changes here; this decides which of them reach a client.
///
/// **The routing rule, and it is the whole of §6's boundary applied to events.** A change in the
/// agent's own profile is published; a change anywhere else — the user's tabs, their spaces, their
/// navigations — is dropped. The agent surface is scoped to one profile for what it can *do* and what
/// it can *read* (SR-1, SR-2, SR-7), and the event channel would be a hole in exactly that boundary if
/// it were not scoped the same way: an agent that cannot read the user's tab title must not be told it
/// when the title changes either.
extension AgentSurfaceHost: AgentEventReporting {
    public func agentEvent(_ event: AgentEvent) {
        // `@MainActor` by the protocol, so this runs where the model is and `currentState()` is a
        // direct read rather than a hop. Fail closed: with no state there is no agent profile, and an
        // event with nowhere to go is dropped rather than broadcast on a guess.
        guard let state = currentState(), Self.shouldPublish(event, state: state) else { return }
        events.publish(event.sseFrame())
    }
}

// MARK: - AgentSurfaceControlling

/// The chrome drives the listener through `BaseKit`'s protocol, so `AgentSurface` stays a leaf (§9)
/// and the window never names this type.
///
/// Every member required here already existed for the surface's own use — the conformance adds no
/// behaviour, it makes the shape explicit and *checkable*, which is the difference between a rule
/// and a convention.
extension AgentSurfaceHost: AgentSurfaceControlling {}
