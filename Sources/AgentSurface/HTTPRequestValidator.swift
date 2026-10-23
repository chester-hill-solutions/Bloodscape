import Foundation

/// Why a request was refused. Every case carries the status code this server answers with
/// (`AGENT-SURFACE.md` §7).
public enum HTTPRejection: Error, Equatable, CustomStringConvertible, Sendable {
    /// The `Host` header was missing, malformed, or not in the allowlist. This is the DNS-rebinding
    /// refusal: `evil.com` that re-resolves to `127.0.0.1` still sends `Host: evil.com`.
    case badHost(String)

    /// The `Origin` header named something other than an allowlisted origin, `null`, or nothing.
    case badOrigin(String)

    /// The `Content-Type` was not `application/json`. Forces a browser to preflight a cross-origin
    /// request, which we then refuse.
    case wrongContentType(String?)

    /// No `Authorization` header at all.
    case missingToken

    /// An `Authorization` header that was not a valid `Bearer <token>`, or whose token was wrong.
    case badToken

    /// The session id named a session that is not live (or none was named where one is required).
    case noSuchSession

    /// The session cap was already reached, so no new session may be created.
    case tooManySessions(limit: Int)

    /// The client is over its rate limit.
    case rateLimited

    /// The HTTP status to answer with. `badHost` is **421 Misdirected Request** (§7 mitigation 1):
    /// the request reached a listener that is not the one it was addressed to.
    public var status: Int {
        switch self {
        case .badHost: 421
        case .badOrigin: 403
        case .wrongContentType: 415
        case .missingToken, .badToken: 401
        case .noSuchSession: 404
        case .tooManySessions, .rateLimited: 429
        }
    }

    /// The headers a refusal carries.
    ///
    /// This is the whole response-header vocabulary this lane produces, and it is an allowlist
    /// rather than a filter, deliberately. §7 non-negotiable 5 is "no CORS headers, ever": an
    /// `Access-Control-Allow-Origin` is the single header that turns "a hostile page can *send* a
    /// request" into "a hostile page can *read* the reply", which is precisely what the token and
    /// the `Host` check exist to prevent. A filter is one spelling away from leaking it; a
    /// vocabulary that does not contain the word cannot leak it at all.
    public var responseHeaders: [String: String] {
        ["Content-Type": "text/plain; charset=utf-8"]
    }

    public var description: String {
        switch self {
        case .badHost(let host):
            host.isEmpty
                ? "Missing or malformed Host header; only the configured loopback hosts are served."
                : "Host '\(host)' is not an allowed host for this listener."
        case .badOrigin(let origin):
            "Origin '\(origin)' is not allowed."
        case .wrongContentType(let value):
            value.map { "Content-Type '\($0)' is not application/json." }
                ?? "A request with a body must send Content-Type: application/json."
        case .missingToken:
            "Missing Authorization header; expected 'Authorization: Bearer <token>'."
        case .badToken:
            "Invalid bearer token."
        case .noSuchSession:
            "No live session matches this request; send a valid Mcp-Session-Id."
        case .tooManySessions(let limit):
            "Too many live sessions (limit \(limit))."
        case .rateLimited:
            "Rate limited."
        }
    }
}

/// The live session facts a verdict may depend on.
///
/// Kept as a value the caller assembles per request, rather than state inside the validator, so the
/// validator stays pure: it owns no clock, no table, and no I/O, and can be tested without a
/// network or a running server. The rate-limit *counter* lives in the transport; this type only
/// carries its current answer in.
public struct HTTPSessionPolicy: Sendable, Equatable {
    /// `agentSurface.maxSessions` (§7). Zero means no session may ever be created.
    public var maxSessions: Int

    /// The ids of sessions that are currently live.
    public var liveSessionIDs: Set<String>

    /// Whether this (already authenticated) client is currently over its rate limit.
    public var isRateLimited: Bool

    public init(maxSessions: Int, liveSessionIDs: Set<String> = [], isRateLimited: Bool = false) {
        self.maxSessions = maxSessions
        self.liveSessionIDs = liveSessionIDs
        self.isRateLimited = isRateLimited
    }
}

/// The four non-negotiables of §7, plus session bookkeeping.
///
/// Pure: it is given a parsed request, the configured allowlist and the live session facts, and it
/// returns a verdict. It performs no I/O and holds no mutable state, so its rules can be tested
/// exhaustively and reasoned about in isolation.
///
/// The checks, in the order they are applied, and why:
///
/// 1. **`Host` must be in the allowlist.** This alone defeats DNS rebinding: a page whose hostname
///    re-resolves to `127.0.0.1` still sends its own name in `Host`.
/// 2. **`Origin` must be absent, `null`, or allowlisted.** Absent must be allowed because a CLI
///    client sends no `Origin` at all, and refusing it would break every legitimate client. `null`
///    is allowed per §7 (sandboxed and `file://` origins); the token is still required, so a page
///    cannot ride on it.
/// 3. **A bearer token, never a cookie.** No ambient credential means CSRF has nothing to ride on.
/// 4. **`Content-Type: application/json`.** A simple form POST (which a browser can send without a
///    preflight) is refused, forcing a preflight we then decline.
/// 5. **Sessions.** A request that continues or ends a session must name a live one; a request that
///    starts a session is allowed only while the cap has room, and an authenticated client that is
///    over its rate limit is refused before any of that.
public struct HTTPRequestValidator: Sendable {

    /// The liveness endpoint. `GET /healthz` answers `200` with an empty body and no information
    /// (§7) — no version, no tool list, and no auth probe. It is therefore the one path that needs
    /// no token — but it still needs an allowed `Host`, so a page cannot even probe it by
    /// rebinding. Declared here so the transport and the tests share the one spelling.
    public static let healthPath = "/healthz"

    private let allowedHosts: Set<String>
    private let allowedOrigins: Set<String>
    private let token: String

    public init(allowedHosts: Set<String>, allowedOrigins: Set<String>, token: String) {
        // Normalise once, here, so comparison is a set lookup rather than a per-request parse.
        // An allowlist entry that is not a valid host is dropped and can never match; a typo shows
        // up as a refused (421) request rather than a silently-permissive rule.
        self.allowedHosts = Set(allowedHosts.compactMap(Self.normalizeHost))
        self.allowedOrigins = Set(allowedOrigins.map(Self.normalizeOrigin))
        self.token = token
    }

    /// The four non-negotiables, with no live session table to consult.
    ///
    /// Because this entry point has no session facts, it applies only the structural session rule
    /// that needs none — a request that does not start a session must name one — and trusts any id
    /// it is given. A transport must use the `policy:` overload below so that session existence,
    /// the session cap and rate limiting are actually enforced.
    public func validate(_ request: HTTPRequest, sessionID: String?) -> Result<Void, HTTPRejection> {
        switch checkPerimeter(request) {
        case .refused(let rejection):
            return .failure(rejection)
        case .healthProbe:
            return .success(())
        case .request:
            if request.method != "POST", sessionID == nil { return .failure(.noSuchSession) }
            return .success(())
        }
    }

    /// The full check: the four non-negotiables, then rate limiting, then session existence and the
    /// cap.
    public func validate(
        _ request: HTTPRequest,
        sessionID: String?,
        policy: HTTPSessionPolicy
    ) -> Result<Void, HTTPRejection> {
        switch checkPerimeter(request) {
        case .refused(let rejection):
            return .failure(rejection)
        case .healthProbe:
            return .success(())
        case .request:
            break
        }

        // Only an identified client is rate-limited: an unauthenticated flood has already been
        // refused above, and counting it here would let it evict a legitimate client's budget.
        if policy.isRateLimited { return .failure(.rateLimited) }

        if let sessionID {
            guard policy.liveSessionIDs.contains(sessionID) else { return .failure(.noSuchSession) }
            return .success(())
        }

        // No session id: this is session *establishment*, which is only legal for the method that
        // starts one, and only while there is room under the cap.
        guard request.method == "POST" else { return .failure(.noSuchSession) }
        guard policy.liveSessionIDs.count < policy.maxSessions else {
            return .failure(.tooManySessions(limit: policy.maxSessions))
        }
        return .success(())
    }

    /// Compares two tokens without leaking, through timing, *where* they first differ.
    ///
    /// This is defence in depth, not the primary protection: the token is 256 bits and unguessable,
    /// and a wrong token and a missing one are answered identically. It removes the last side
    /// channel — a naive `==` on `String` returns at the first differing byte, so an attacker who
    /// can time responses can recover the token one byte at a time.
    ///
    /// It must also never be a licence to log a token: a constant-time comparison still puts the
    /// secret, in full, into a string that could reach a log if a caller is careless. Compare, then
    /// forget.
    ///
    /// The loop runs `max(count)` iterations and folds the length difference in rather than
    /// returning early, so it reveals only the *longer* length (both tokens' lengths being
    /// observable anyway) and never the position of the first mismatch.
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)

        var difference = left.count ^ right.count
        let length = max(left.count, right.count)
        for index in 0..<length {
            let a: UInt8 = index < left.count ? left[index] : 0
            let b: UInt8 = index < right.count ? right[index] : 0
            difference |= Int(a ^ b)
        }
        return difference == 0
    }

    // MARK: Perimeter

    private enum Perimeter {
        case request
        case healthProbe
        case refused(HTTPRejection)
    }

    private func checkPerimeter(_ request: HTTPRequest) -> Perimeter {
        // 1. Host — the DNS-rebinding defence, checked before anything the peer can influence.
        guard let rawHost = request.headers["host"],
              let host = Self.normalizeHost(rawHost),
              allowedHosts.contains(host) else {
            return .refused(.badHost(request.headers["host"] ?? ""))
        }

        // 2. Origin — checked next, because a hostile page that manages to address the listener
        // directly (not via rebinding) announces itself here. Absent is allowed (CLI clients);
        // `null` is allowed per §7. An empty or unparseable Origin is refused rather than treated
        // as absent: a peer that sent the header at all is browser-shaped, and silence about which
        // page it is does not mean there is no page.
        if let origin = request.headers["origin"] {
            let normalized = Self.normalizeOrigin(origin)
            if normalized != "null", !allowedOrigins.contains(normalized) {
                return .refused(.badOrigin(origin))
            }
        }

        // Liveness answers without a token, and without leaking anything (see `healthPath`).
        if request.method == "GET", request.path == Self.healthPath { return .healthProbe }

        // 3. Bearer token, never a cookie.
        guard let authorization = request.headers["authorization"] else {
            return .refused(.missingToken)
        }
        guard let presented = Self.bearerToken(in: authorization),
              Self.constantTimeEquals(presented, token) else {
            return .refused(.badToken)
        }

        // 4. Content-Type must be JSON. Required whenever a body may be present (POST); when a
        // Content-Type is present on any method it must still be JSON, because a JSON-only server
        // has no business accepting another media type.
        if let contentType = request.headers["content-type"] {
            if Self.mediaType(of: contentType) != "application/json" {
                return .refused(.wrongContentType(contentType))
            }
        } else if request.method == "POST" {
            return .refused(.wrongContentType(nil))
        }

        return .request
    }

    // MARK: Host and Origin normalisation

    /// Normalises a `Host` value to `host[:port]`, or `nil` if it is not a form we serve.
    ///
    /// **The host is compared case-insensitively; the port must match exactly.**
    ///
    /// Hostnames are case-insensitive (RFC 1034/4343), so `LOCALHOST:8765` and `localhost:8765`
    /// name the same host and refusing the former would break a legitimate client for no security
    /// gain — a page on `evil.com` cannot cause the browser to send `Host: LOCALHOST`. Only the
    /// port distinguishes our ephemeral listener from some *other* local service, so a wrong port
    /// (or a missing one) is a different host as far as this check is concerned, and must not be
    /// accepted.
    private static func normalizeHost(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Reject anything that is not a bare host[:port]: no userinfo, no path, no query, no
        // fragment, no backslash, no percent-escape. These spellings can make a front-end and this
        // check disagree about what the host even is.
        guard !trimmed.contains(where: { "/@?#\\%".contains($0) }) else { return nil }
        guard !trimmed.contains(where: { $0.isWhitespace }) else { return nil }

        if trimmed.hasPrefix("[") {
            // IPv6 literal: [::1] or [::1]:8765
            guard let close = trimmed.firstIndex(of: "]") else { return nil }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close]).lowercased()
            guard !host.isEmpty else { return nil }
            let rest = trimmed[trimmed.index(after: close)...]
            if rest.isEmpty { return host }
            guard rest.hasPrefix(":") else { return nil }
            let port = String(rest.dropFirst())
            guard isPort(port) else { return nil }
            return "\(host):\(port)"
        }

        let colons = trimmed.filter { $0 == ":" }.count
        if colons == 0 { return trimmed.lowercased() }
        // More than one colon without brackets is not a Host spelling we accept.
        guard colons == 1, let colon = trimmed.firstIndex(of: ":") else { return nil }
        let host = String(trimmed[trimmed.startIndex..<colon]).lowercased()
        let port = String(trimmed[trimmed.index(after: colon)...])
        guard !host.isEmpty, isPort(port) else { return nil }
        return "\(host):\(port)"
    }

    /// Origins are `scheme://host[:port]`; scheme and host are case-insensitive, so lower-casing the
    /// whole value compares them correctly.
    private static func normalizeOrigin(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func isPort(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isASCII && $0.isNumber }
    }

    // MARK: Bearer and media type

    /// Extracts the token from an `Authorization: Bearer <token>` value, or `nil` if the header is
    /// not a well-formed bearer credential. A different scheme (`Basic`, …) is not a bearer token
    /// and is refused as `.badToken`.
    private static func bearerToken(in authorization: String) -> String? {
        let parts = authorization.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let value = String(parts[1])
        return value.isEmpty ? nil : value
    }

    /// The media type of a `Content-Type`, with parameters removed: `application/json; charset=utf-8`
    /// yields `application/json`. Parameters are ignored but the type is not: only JSON is accepted.
    private static func mediaType(of contentType: String) -> String {
        let essence = contentType
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? ""
        return essence.trimmingCharacters(in: .whitespaces).lowercased()
    }
}
