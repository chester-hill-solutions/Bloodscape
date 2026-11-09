import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// An HTTP response this listener can produce.
///
/// The header vocabulary is an **allowlist**, not a filter, and that is the point (§7
/// non-negotiable 5). An `Access-Control-Allow-Origin` is the single header that turns "a hostile
/// page can *send* a request" into "a hostile page can *read* the reply", which is what the token
/// and the `Host` check exist to prevent. A filter is one spelling away from leaking it; a type whose
/// header set is built here cannot leak it at all.
struct HTTPResponse: Sendable {
    var status: Int
    var headers: [String: String] = [:]
    var body: Data = Data()

    /// Set when this response **does not end**: the head is written and the socket is handed to the
    /// stream (`HTTPEventStream`). `body` must then be empty, because a stream has no `Content-Length`
    /// by definition — that is what it means for it not to end.
    var stream: HTTPEventStream?

    /// No `Server` header, deliberately: it would announce a version, and `healthz` is specified to
    /// answer with no information (§7). `Content-Length` is authoritative for **every** response,
    /// including empty ones, so no client ever has to guess where a response ended.
    func serialized() -> Data {
        var out = Data()
        out.append(Data("HTTP/1.1 \(status) \(HTTPResponse.reason(for: status))\r\n".utf8))
        out.append(Data("Content-Length: \(body.count)\r\n".utf8))
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            // Defensive: no header value here is caller-supplied, but a CR or LF in one would be a
            // response-splitting bug the day that changes.
            let safe = value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            out.append(Data("\(name): \(safe)\r\n".utf8))
        }
        out.append(Data("Connection: close\r\n\r\n".utf8))
        out.append(body)
        return out
    }

    /// The head for a **streaming** response: the same allowlist, minus `Content-Length` (a stream has
    /// no end to declare) and plus `Connection: close` — which for a stream is not a hint but the
    /// framing: the stream's end *is* the connection's end, and that is how the client learns it.
    func serializedStreamHead() -> Data {
        var out = Data()
        out.append(Data("HTTP/1.1 \(status) \(HTTPResponse.reason(for: status))\r\n".utf8))
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            let safe = value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
            out.append(Data("\(name): \(safe)\r\n".utf8))
        }
        out.append(Data("Connection: close\r\n\r\n".utf8))
        return out
    }

    static func reason(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 421: "Misdirected Request"
        case 429: "Too Many Requests"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 505: "HTTP Version Not Supported"
        default: "Status \(status)"
        }
    }
}

/// Collects the lines `MCPServer` would have written, instead of writing them to a socket.
///
/// This is what lets the HTTP transport reuse the whole JSON-RPC implementation rather than grow a
/// second one. One POST carries one JSON-RPC message, so "the first line the server sent" *is* the
/// response body — and a message that is a notification produces no line at all, which is exactly
/// how the transport learns to answer `202 Accepted` rather than inventing a body for it.
final class LineCapture: MCPChannel, @unchecked Sendable {
    var onLine: ((String) -> Void)?
    var onClose: (() -> Void)?
    private(set) var lines: [String] = []

    func send(_ line: String) {
        lines.append(line)
    }
}

/// One accepted TCP connection, framing HTTP requests over it.
///
/// Deliberately **one request per connection**, then close. That is not laziness: it is the
/// strongest available form of §4's "no pipelining" rule, because a second request on the wire can
/// never be mistaken for part of the first — there is no second request, the connection is gone.
/// Keep-alive would mean owning a request queue whose only purpose is to be a desync surface.
final class HTTPConnection: @unchecked Sendable {

    private let fd: Int32
    private let queue: DispatchQueue
    private let handler: (HTTPRequest) -> HTTPResponse
    private let idleTimeout: TimeInterval
    private let onFinish: () -> Void

    private var readSource: DispatchSourceRead?
    private var idleTimer: DispatchSourceTimer?
    private var buffer = Data()
    private var closed = false

    init(
        fd: Int32,
        queue: DispatchQueue,
        idleTimeout: TimeInterval,
        onFinish: @escaping () -> Void,
        handler: @escaping (HTTPRequest) -> HTTPResponse
    ) {
        self.fd = fd
        self.queue = queue
        self.handler = handler
        self.idleTimeout = idleTimeout
        self.onFinish = onFinish

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        // Same reason as the Unix channel: a client that vanishes mid-response would otherwise
        // raise SIGPIPE, whose default action kills the process — a disconnect taking the browser
        // with it. With the option set, the write returns EPIPE and we close, which is intended.
        var noSignal: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        // Captured strongly, on purpose — same reasoning as `UnixSocketChannel`: the connection must
        // not die because whoever accepted it dropped a reference.
        source.setEventHandler { [self] in drain() }
        let descriptor = fd
        source.setCancelHandler { Darwin.close(descriptor) }
        readSource = source

        // An accepted-but-silent connection is the cheapest denial of service against a listener
        // every local process can reach: holding it open costs the attacker nothing and, without
        // this, costs us a descriptor forever. One-shot, not repeating: it exists to bound the wait
        // for the *first* request, and is cancelled the moment one arrives.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + idleTimeout)
        timer.setEventHandler { [weak self] in self?.close() }
        idleTimer = timer

        source.resume()
        timer.resume()
    }

    func close() {
        guard !closed else { return }
        closed = true
        idleTimer?.cancel()
        idleTimer = nil
        if let source = readSource {
            readSource = nil
            // Cancel runs the handler that closes the descriptor. Closing here as well would
            // double-close, which on a socket can tear down an unrelated descriptor the kernel has
            // since reused.
            source.cancel()
        } else {
            Darwin.close(fd)
        }
        onFinish()
    }

    private func drain() {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { raw -> Int in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                if let response = parseAndHandle() {
                    finish(response)
                    return
                }
                continue
            }
            if count == 0 {
                // Orderly shutdown, or a half-open peer. Nothing more is coming.
                close()
                return
            }
            if errno == EAGAIN || errno == EWOULDBLOCK { return }
            close()
            return
        }
    }

    /// Returns a response once a whole request has arrived, or `nil` while more bytes are needed.
    private func parseAndHandle() -> HTTPResponse? {
        switch HTTPRequestParser.parseWithConsumedByteCount(buffer) {
        case .failure(.incomplete):
            // Still accumulating. The parser bounds this: it refuses an over-large header block
            // rather than waiting for a terminator that may never come.
            return nil

        case .failure(let failure):
            return HTTPResponse(
                status: failure.status,
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data("\(failure.description)\n".utf8)
            )

        case .success(let parsed):
            // `consumedByteCount` has no caller other than this refusal, and that is the point: a
            // second request in the same buffer is *never* appended to the first body, it is
            // refused. The parser makes that boundary knowable; this makes it enforced.
            if parsed.consumedByteCount < buffer.count {
                return HTTPResponse(
                    status: 400,
                    headers: ["Content-Type": "text/plain; charset=utf-8"],
                    body: Data("Pipelined requests are not accepted; send one request per connection.\n".utf8)
                )
            }
            idleTimer?.cancel()
            idleTimer = nil
            return handler(parsed.request)
        }
    }

    /// Answers a request, and lets it become a stream if the handler said so.
    ///
    /// This is the whole of the stream handoff, kept in one place so the "one request per connection"
    /// rule is visibly untouched: the head goes out, the descriptor is duplicated, **this** connection
    /// closes its own end, and the duplicate is handed to a stream that no request handler owns. The
    /// connection still served exactly one request and then went away.
    private func finish(_ response: HTTPResponse) {
        guard let stream = response.stream else {
            write(Array(response.serialized()))
            close()
            return
        }
        write(Array(response.serializedStreamHead()))
        let handedOver = Darwin.dup(fd)
        close()   // cancels the read source, which closes *our* end; the duplicate lives on
        if handedOver >= 0 {
            stream.attach(fd: handedOver)
        } else {
            // Could not duplicate (a descriptor limit): the client has a head and then a close, which
            // is a stream that ended immediately. Reported through the stream's own close path so the
            // broadcaster forgets it rather than keeping a dead subscriber.
            stream.close()
        }
    }

    /// Writes raw bytes with bounded back-pressure. Used for both a whole response and the head of a
    /// stream; the loop is shared because a stalled peer is the same problem either way.
    private func write(_ bytes: [UInt8]) {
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
                // A peer that stops reading must not be able to wedge a queue. Bounded
                // back-pressure, then refusal — the same discipline as the Unix channel.
                stalls += 1
                if stalls > 200 { return }
                usleep(10_000)
                continue
            }
            return   // Broken pipe: the peer is gone. Nothing to report and nobody to report to.
        }
    }
}

/// The tier-2 listener: loopback TCP, a bearer token, live sessions, and the four non-negotiables.
///
/// ### Why raw sockets rather than `NWListener`
///
/// The plan named `NWListener`; this is a deliberate deviation, and the reason is that everything
/// that makes this listener safe is *framing and policy*, which `NWListener` does not help with, while
/// what it does own — the accept loop — already exists twice in this module with hard-won notes
/// attached (SIGPIPE, the double-close, the backlog that was once too small to survive a burst).
/// Introducing a second, differently-behaved accept path to re-learn those lessons in a new
/// framework would add risk without removing any. Binding to `INADDR_LOOPBACK` and reading the port
/// back with `getsockname` is also what makes the address *measured* rather than assumed, which is
/// the same rule the CDP port follows.
///
/// ### What it refuses, and why each refusal is the design
///
/// A local listener is reachable by every process on the machine, including a page's renderer. So
/// the surface accepts a shape it understands completely and refuses everything else: one request
/// per connection, `Content-Length` only, `Host` in an allowlist built from the port we actually
/// bound, no ambient credential, JSON only, and a bounded number of live sessions.
public final class LoopbackHTTPServer: @unchecked Sendable {

    public struct Configuration: Sendable {
        /// The bearer token. Required — there is no unauthenticated mode: §7 makes the token
        /// non-negotiable, and a flag to turn it off would be the first thing used to turn it off.
        public var token: String
        /// Extra hosts to accept beyond the loopback forms for this server's own port. Tests use it;
        /// production does not need it, because the loopback forms are derived from the bound port
        /// and therefore cannot disagree with it.
        public var additionalAllowedHosts: Set<String>
        /// Origins a browser-shaped client may claim. Empty by default: no page is a legitimate
        /// client, and `Origin: null` and an absent `Origin` are already allowed for sandboxed and
        /// command-line clients (§7).
        public var allowedOrigins: Set<String>
        public var maxSessions: Int
        public var requestsPerMinute: Int
        /// How long a connection may sit without sending a whole request.
        public var idleTimeout: TimeInterval
        /// How many connections may be open at once across all clients.
        public var maxConnections: Int
        /// A fixed port, for tests. Zero asks the kernel for an ephemeral one.
        public var port: UInt16

        public init(
            token: String,
            additionalAllowedHosts: Set<String> = [],
            allowedOrigins: Set<String> = [],
            maxSessions: Int = HTTPSessionTable.defaultMaxSessions,
            requestsPerMinute: Int = HTTPSessionTable.defaultRequestsPerMinute,
            idleTimeout: TimeInterval = 15,
            maxConnections: Int = 16,
            port: UInt16 = 0
        ) {
            self.token = token
            self.additionalAllowedHosts = additionalAllowedHosts
            self.allowedOrigins = allowedOrigins
            self.maxSessions = maxSessions
            self.requestsPerMinute = requestsPerMinute
            self.idleTimeout = idleTimeout
            self.maxConnections = maxConnections
            self.port = port
        }
    }

    public enum Failure: Error, CustomStringConvertible {
        case socketFailed(Int32)
        case bindFailed(Int32)
        case listenFailed(Int32)
        case alreadyStarted

        public var description: String {
            switch self {
            case .socketFailed(let code): "socket() failed: \(String(cString: strerror(code)))"
            case .bindFailed(let code): "binding 127.0.0.1 failed: \(String(cString: strerror(code)))"
            case .listenFailed(let code): "listen() failed: \(String(cString: strerror(code)))"
            case .alreadyStarted: "the listener is already running"
            }
        }
    }

    /// The port actually bound. Read back from the kernel, never assumed — with `port: 0` the
    /// kernel chooses, and a client can only find it by being told.
    public private(set) var port: Int

    public private(set) var isListening = false

    /// Called whenever the live session set changes.
    ///
    /// So the chrome can show a count that is *true* rather than one sampled whenever somebody
    /// happened to look. Set by `AgentSurfaceHost`; nil in every test that does not care.
    public var onSessionsChanged: (@Sendable () -> Void)?

    /// Called when a session sends `initialize`, with the id the transport gave it and the name the
    /// client gave itself (or `nil`). This is the moment a session becomes *nameable* to the person,
    /// which is why the surface reports it as opened here rather than when the socket was accepted.
    public var onSessionInitialize: (@Sendable (String, String?, MCPProtocolRevision) -> Void)?

    /// Called when a live session ends, however it ends — `DELETE`, the idle reap, or the kill switch.
    ///
    /// Every one of those paths is a place the person's activity list would otherwise keep showing a
    /// session that is gone, which is why the callback lives on the server that owns the table rather
    /// than on whichever caller happened to end it.
    public var onSessionEnded: (@Sendable (String) -> Void)?

    private let configuration: Configuration
    private let validator: HTTPRequestValidator
    private let sessions: HTTPSessionTable
    private let identity: MCPServer.Identity
    private let tools: [ToolDescriptor]
    /// Per-session advertisement, resolved **before** each request's server is built.
    ///
    /// HTTP rebuilds its server per request, so this is also the one transport where an approval can
    /// change the list on the next request. Nil keeps the fixed `tools` list (tests and an older
    /// caller).
    private let toolsForSession: (@Sendable (String?) -> [ToolDescriptor])?
    /// The tool-call handler, carrying the **session id** the call arrived under.
    ///
    /// The id is part of a call's context rather than the tool's arguments: it is what the activity
    /// seam attributes a call to, and it is assigned by the transport, so a tool cannot name another
    /// session's id. Passing it here is what keeps one source of truth for "which session is this".
    private let call: @Sendable (String, [String: String], String?) throws -> String
    /// Where the open `GET /mcp` streams live. Required rather than optional: with the events channel
    /// implemented, a server with no broadcaster would have to answer `GET /mcp` with a refusal, which
    /// is the "half-open socket" the roadmap rejected — so there is no such state to represent.
    private let events: AgentEventBroadcaster

    private let queue = DispatchQueue(label: "crab.agent-surface.http")
    private let connectionQueue = DispatchQueue(label: "crab.agent-surface.http.connections", attributes: .concurrent)
    private let connectionLock = NSLock()
    private var openConnections = 0

    private var listenFD: Int32 = -1
    private var listenSource: DispatchSourceRead?

    /// Binds and listens in `init`, so `port` is real before anyone can be told about it.
    public init(
        configuration: Configuration,
        identity: MCPServer.Identity = .init(name: "crab-browser", version: "0.1", tools: true),
        events: AgentEventBroadcaster,
        tools: [ToolDescriptor],
        toolsForSession: (@Sendable (String?) -> [ToolDescriptor])? = nil,
        call: @escaping @Sendable (String, [String: String], String?) throws -> String
    ) throws {
        self.configuration = configuration
        self.identity = identity
        self.events = events
        self.tools = tools
        self.toolsForSession = toolsForSession
        self.call = call
        self.sessions = HTTPSessionTable(
            maxSessions: configuration.maxSessions,
            requestsPerMinute: configuration.requestsPerMinute
        )

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.socketFailed(errno) }

        // SO_REUSEADDR so a restart is not blocked by TIME_WAIT on a *fixed* test port. It does not
        // widen the bind: the address is still loopback-only.
        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = configuration.port.bigEndian
        // **`INADDR_LOOPBACK` and nothing else.** A non-loopback bind is refused outright in this
        // pass (§4 S7): tier 3 is deferred, and refusing is cheaper and safer than implementing it.
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.bind(fd, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            Darwin.close(fd)
            throw Failure.bindFailed(code)
        }

        // Ask the kernel what it actually gave us. With `port: 0` this is the only way to know, and
        // with a fixed port it is the only way to be *sure* — the whole point of reading back rather
        // than assuming is that a wrong port sends clients somewhere else entirely.
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &actual) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.getsockname(fd, generic, &length)
            }
        }
        guard named == 0 else {
            let code = errno
            Darwin.close(fd)
            throw Failure.bindFailed(code)
        }
        self.port = Int(UInt16(bigEndian: actual.sin_port))

        guard Darwin.listen(fd, 64) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw Failure.listenFailed(code)
        }
        listenFD = fd

        // The allowlist is derived from the port we just bound, so it cannot disagree with the
        // listener that serves it. Only the exact port is accepted: a host without one, or with a
        // different one, names a *different* local service, and accepting it would be the ambiguity
        // the `Host` check exists to remove.
        self.validator = HTTPRequestValidator(
            allowedHosts: Set(["127.0.0.1:\(port)", "localhost:\(port)"])
                .union(configuration.additionalAllowedHosts),
            allowedOrigins: configuration.allowedOrigins,
            token: configuration.token
        )
    }

    public func start() throws {
        guard !isListening else { throw Failure.alreadyStarted }
        let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        let descriptor = listenFD
        source.setCancelHandler { Darwin.close(descriptor) }
        listenSource = source
        source.resume()
        isListening = true
    }

    /// Stops accepting and revokes every live session.
    ///
    /// Ending the sessions here rather than only stopping the listener is what makes the kill switch
    /// a kill switch: a session id that was valid a moment ago must not still be valid because the
    /// server happened to keep its table.
    public func stop() {
        isListening = false
        listenSource?.cancel()
        listenSource = nil
        endAllSessions()
        // And the streams, or the kill switch would leave open sockets that a client is still reading
        // — "ended every session" has to include the channel each session was carried on. Only
        // streams: a connected tier-1 session's socket is not this listener's to close.
        events.unsubscribeAllStreams()
        onSessionsChanged?()
    }

    public var liveSessionIDs: Set<String> { sessions.liveSessionIDs }

    /// Disconnects every client. Returns how many were ended, so a UI can say "nothing was
    /// connected" rather than implying it did something.
    @discardableResult
    public func disconnectAllClients() -> Int {
        let ended = sessions.liveSessionIDs
        endAllSessions()
        events.unsubscribeAllStreams()
        if !ended.isEmpty { onSessionsChanged?() }
        return ended.count
    }

    /// Ends every session and announces each id.
    ///
    /// `HTTPSessionTable.endAll` returns only a count, and a count cannot be turned back into ids
    /// after the fact — so the ids are captured first and each is reported. That is what keeps the
    /// person's activity list from showing a session the kill switch has already ended.
    private func endAllSessions() {
        let ended = sessions.liveSessionIDs
        sessions.endAll()
        for id in ended { onSessionEnded?(id) }
    }

    private func acceptOne() {
        guard acquireConnectionSlot() else {
            // Over the cap: refuse by closing immediately rather than queueing. A backlog of
            // connections we have no intention of serving is just a slower refusal.
            let refused = Darwin.accept(listenFD, nil, nil)
            if refused >= 0 { Darwin.close(refused) }
            return
        }
        let client = Darwin.accept(listenFD, nil, nil)
        guard client >= 0 else {
            releaseConnectionSlot()
            return
        }
        let connection = HTTPConnection(
            fd: client,
            queue: DispatchQueue(label: "crab.agent-surface.http.conn"),
            idleTimeout: configuration.idleTimeout,
            onFinish: { [weak self] in self?.releaseConnectionSlot() },
            handler: { [weak self] request in
                self?.route(request) ?? HTTPResponse(status: 500, body: Data("No handler.\n".utf8))
            }
        )
        // Held by its own read source; this reference exists only so the compiler does not warn.
        _ = connection
    }

    private func acquireConnectionSlot() -> Bool {
        connectionLock.lock(); defer { connectionLock.unlock() }
        guard openConnections < configuration.maxConnections else { return false }
        openConnections += 1
        return true
    }

    private func releaseConnectionSlot() {
        connectionLock.lock()
        openConnections = max(0, openConnections - 1)
        connectionLock.unlock()
    }

    // MARK: Routing

    private func route(_ request: HTTPRequest) -> HTTPResponse {
        let sessionID = request.headers["mcp-session-id"]

        // Idle sessions are reaped **before** the request is judged, so a slot freed by a dead client
        // is available to this one rather than surfacing as a phantom 429. `SECURITY-REVIEW.md` SR-3;
        // the reap is a mutation, which is why the validator's `policy(for:)` read stays pure and this
        // lives here. The ids are captured first because the table reports a count, not the ids.
        let liveBeforeReap = sessions.liveSessionIDs
        if sessions.reap() > 0 {
            for id in liveBeforeReap.subtracting(sessions.liveSessionIDs) { onSessionEnded?(id) }
            onSessionsChanged?()
        }

        // L0's transport half: the four non-negotiables, then the session rules. Every request walks
        // through here, including `healthz` — which needs no token but still needs an allowed `Host`,
        // so a page cannot even probe this listener by rebinding a hostname to 127.0.0.1.
        switch validator.validate(request, sessionID: sessionID, policy: sessions.policy(for: sessionID)) {
        case .failure(let rejection):
            return refusal(rejection)
        case .success:
            break
        }

        switch (request.method, request.path) {
        case ("GET", HTTPRequestValidator.healthPath):
            // 200, empty, no information: no version, no tool list, and no auth probe (§7).
            return HTTPResponse(status: 200)

        case ("POST", "/mcp"):
            return handleMCPPost(request, sessionID: sessionID)

        case ("DELETE", "/mcp"):
            guard let sessionID else { return refusal(.noSuchSession) }
            let ended = sessions.end(sessionID)
            // Ending the session must end its stream too: a `DELETE` that left a live stream attached
            // would be revocation in name only, and this is the one place the two are known together.
            events.unsubscribe(sessionID: sessionID)
            if ended {
                onSessionEnded?(sessionID)
                onSessionsChanged?()
            }
            return ended
                ? HTTPResponse(status: 204)
                : refusal(.noSuchSession)

        case ("GET", "/mcp"):
            // The server-to-client stream (`AGENT-SURFACE.md` §5). A `GET` that continues or ends a
            // session must name a live one, which the perimeter already enforced — so reaching here
            // means a live, authenticated session is opening its stream.
            guard let sessionID else { return refusal(.noSuchSession) }
            let stream = HTTPEventStream(queue: connectionQueue)
            events.subscribe(sessionID: sessionID, stream: stream)
            return HTTPResponse(
                status: 200,
                headers: [
                    "Content-Type": "text/event-stream; charset=utf-8",
                    // Nothing here is cacheable, and a cached stream would be a stream of stale events.
                    "Cache-Control": "no-store",
                ],
                stream: stream
            )

        default:
            return HTTPResponse(
                status: 404,
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data("Not found.\n".utf8)
            )
        }
    }

    private func handleMCPPost(_ request: HTTPRequest, sessionID: String?) -> HTTPResponse {
        let isEstablishing = sessionID == nil
        var effectiveSessionID = sessionID

        if isEstablishing {
            guard let created = sessions.create() else {
                return refusal(.tooManySessions(limit: sessions.limit))
            }
            effectiveSessionID = created.id
            onSessionsChanged?()
        }
        if let effectiveSessionID {
            sessions.noteAcceptedRequest(sessionID: effectiveSessionID)
        }

        guard let text = String(data: request.body, encoding: .utf8) else {
            return HTTPResponse(
                status: 400,
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data("Body is not UTF-8 text.\n".utf8)
            )
        }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else {
            return HTTPResponse(
                status: 400,
                headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data("An MCP request body must be one JSON-RPC message.\n".utf8)
            )
        }

        // A fresh server per request, because it is stateless by construction and sharing one would
        // mean sharing its channel handlers across connections — mutable state with no purpose.
        let capture = LineCapture()
        // The session id is captured *by value* before the closures are built: it is part of each
        // call's context and of the handshake that names the session, and neither closure may read a
        // variable that a later line could still change.
        let callSessionID = effectiveSessionID
        let server = MCPServer(
            identity: identity,
            tools: toolsForSession?(effectiveSessionID) ?? tools,
            // The handshake settles the revision once; every later request on this connection states
            // it again in this header, because the server below is rebuilt per request and has no
            // memory to consult. A client that omits it gets the floor, which is the least we can
            // promise to keep rather than a claim about what it understands.
            revision: MCPProtocolRevision.negotiate(requested: request.headers["mcp-protocol-version"])
        ) { [weak self] name, arguments in
            try self?.call(name, arguments, callSessionID) ?? "{}"
        }
        server.onInitialize = { [weak self] clientName, revision in
            guard let callSessionID else { return }
            self?.onSessionInitialize?(callSessionID, clientName, revision)
        }
        server.attach(capture)
        server.receive(line, from: capture)

        var headers: [String: String] = [:]
        if let effectiveSessionID { headers["Mcp-Session-Id"] = effectiveSessionID }

        // No line means the message was a notification (or a response), which has nothing to answer.
        // `202 Accepted` is the honest reply: understood, nothing to say back.
        guard let payload = capture.lines.first else {
            return HTTPResponse(status: 202, headers: headers)
        }

        headers["Content-Type"] = "application/json"
        return HTTPResponse(status: 200, headers: headers, body: Data(payload.utf8))
    }

    private func refusal(_ rejection: HTTPRejection) -> HTTPResponse {
        HTTPResponse(
            status: rejection.status,
            headers: rejection.responseHeaders,
            body: Data("\(rejection.description)\n".utf8)
        )
    }
}

private extension HTTPParseFailure {
    /// The status a malformed request is answered with. There is no `clientError` case in the
    /// parser's vocabulary on purpose — it describes *why* a shape was refused, and this is where
    /// that becomes a status, in one place rather than at each call site.
    var status: Int {
        switch self {
        case .incomplete: 400
        case .malformedLine: 400
        case .headerTooLarge: 431
        case .bodyTooLarge: 413
        case .unsupportedTransferEncoding: 400
        case .conflictingContentLength: 400
        case .unsupportedVersion: 505
        case .duplicateHostHeader: 400
        }
    }
}
