import Foundation
import Security

/// The bearer credential for the tier-2 listener (`AGENT-SURFACE.md` §7, non-negotiable 2).
///
/// **Off by default, and this type exists only while it is on.** §7's second non-negotiable is that
/// the listener demands a bearer token *rather than a cookie*, because an ambient credential is what
/// CSRF rides on; a token the client has to be *told* has nothing to ride on at all.
///
/// Three properties are load-bearing, and each is a decision rather than a default:
///
/// - **256 bits from the system CSPRNG.** Guessing is not the threat model, so the token is not
///   derived from anything guessable — not a pid, not a timestamp, not a uuid that happens to look
///   random.
/// - **Never printed, never persisted.** `description` is deliberately redacted, so the one accident
///   that matters — `\(token)` landing in a log — cannot happen. §7 also forbids persisting it
///   across a restart, which is why `AgentSurfaceHost` holds it in memory and the *discovery file
///   does not carry it*: that file is world-readable, so a token in it would be readable by every
///   process on the machine, which is exactly the threat tier 2 adds.
/// - **Compared in constant time** — but not here. `HTTPRequestValidator.constantTimeEquals` owns
///   that, because the comparison belongs with the request, not with the secret.
public struct AgentToken: Sendable, Equatable, CustomStringConvertible {

    /// Lower-case hex, 64 characters (32 bytes = 256 bits).
    public let hex: String

    public init(hex: String) {
        self.hex = hex
    }

    /// 256 bits from the system CSPRNG.
    public static func mint() -> AgentToken {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            // This does not happen in practice — but an unguarded `precondition` would turn a
            // failure of a *security* feature into a *launch* failure, which is the wrong trade.
            // Fall back to the other CSPRNG rather than refuse to start.
            var generator = SystemRandomNumberGenerator()
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: .min ... .max, using: &generator)
            }
        }
        return AgentToken(hex: bytes.map { String(format: "%02x", $0) }.joined())
    }

    /// What a client sends: `Authorization: Bearer <hex>`.
    public var authorizationHeader: String { "Bearer \(hex)" }

    /// Four leading characters are enough to tell two minted tokens apart in a UI, and the rest
    /// cannot be recovered from this form.
    public var fingerprint: String { String(hex.prefix(4)) + "…" }

    /// Redacted on purpose: an interpolated token must never reach a log (§7, non-negotiable 2).
    public var description: String { "<AgentToken \(fingerprint), 256-bit, redacted>" }
}

/// The live sessions of the tier-2 listener, and the rate limiter, as one lock-guarded object.
///
/// Both live here because both are *facts about live sessions*, and `HTTPRequestValidator` is
/// deliberately pure: it is handed an `HTTPSessionPolicy` snapshot and returns a verdict, so its
/// rules can be tested with no clock and no network. Something still has to own the clock and the
/// counters. This is that thing, and it is the only mutable state the HTTP transport has.
///
/// The cap and the rate limit are not hardening for their own sake (§7): the listener is reachable
/// by every process on the machine, so "how many clients may be live" and "how fast may one call"
/// have to be answered by *us* rather than by whoever connects.
public final class HTTPSessionTable: @unchecked Sendable {

    /// §7. Four is enough for one person running an agent plus a `curl` check, and small enough that
    /// a runaway client cannot fill the table.
    public static let defaultMaxSessions = 4

    /// A per-session budget: generous for an agent reading a workspace, finite for a loop. The
    /// window is a minute and there is no burst credit, because a burst is what this exists to bound.
    public static let defaultRequestsPerMinute = 120

    private struct Record {
        /// When this session was last used. A session quiet for longer than `sessionTTL` is reaped —
        /// see ``reap(now:)``. This is the field that bounds a dead client's hold on a slot.
        var lastSeenAt: Date
        var windowStart: Date
        var count: Int
    }

    /// How long a session may sit unused before it is reaped.
    ///
    /// An hour: far longer than any real agent turn, short enough that a crashed client's slot comes
    /// back within a working day. Generous on purpose — expiring a *live* session mid-run would be a
    /// worse failure than the one this fixes.
    public static let defaultSessionTTL: TimeInterval = 3600

    private let lock = NSLock()
    private var records: [String: Record] = [:]
    private let maxSessions: Int
    private let requestsPerMinute: Int
    private let window: TimeInterval
    private let sessionTTL: TimeInterval

    public init(
        maxSessions: Int = HTTPSessionTable.defaultMaxSessions,
        requestsPerMinute: Int = HTTPSessionTable.defaultRequestsPerMinute,
        window: TimeInterval = 60,
        sessionTTL: TimeInterval = HTTPSessionTable.defaultSessionTTL
    ) {
        self.maxSessions = maxSessions
        self.requestsPerMinute = requestsPerMinute
        self.window = window
        self.sessionTTL = sessionTTL
    }

    public var limit: Int { maxSessions }

    public var liveSessionIDs: Set<String> {
        lock.lock(); defer { lock.unlock() }
        return Set(records.keys)
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return records.count
    }

    /// A new session, or `nil` when the cap is already reached.
    ///
    /// The id is prefixed `ms_` so it is recognisable as a session id rather than a tab or profile
    /// id, and generation is 128 bits of the same CSPRNG as the token: a session id is a bearer
    /// credential too (it names a live client), so it must not be guessable either.
    public func create(now: Date = Date()) -> HTTPSession? {
        lock.lock(); defer { lock.unlock() }
        guard records.count < maxSessions else { return nil }
        let id = "ms_" + AgentToken.mint().hex.prefix(32)
        records[String(id)] = Record(lastSeenAt: now, windowStart: now, count: 0)
        return HTTPSession(id: String(id), createdAt: now)
    }

    /// The snapshot the validator needs, carrying the rate-limit verdict **for the session this
    /// request names**. An unnamed request (session establishment) is never rate-limited here: an
    /// unauthenticated flood has already been refused by the perimeter, and counting it would let it
    /// spend a legitimate client's budget.
    public func policy(for sessionID: String?, now: Date = Date()) -> HTTPSessionPolicy {
        lock.lock(); defer { lock.unlock() }
        var limited = false
        if let sessionID, let record = records[sessionID] {
            limited = isOverLimit(record, now: now)
        }
        return HTTPSessionPolicy(
            maxSessions: maxSessions,
            liveSessionIDs: Set(records.keys),
            isRateLimited: limited
        )
    }

    /// Records one accepted request. This is what makes the *next* `policy(for:)` know the budget;
    /// the window rolls on its own, so a client that waits recovers without any timer of ours.
    public func noteAcceptedRequest(sessionID: String, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        guard var record = records[sessionID] else { return }
        record.lastSeenAt = now
        if now.timeIntervalSince(record.windowStart) >= window {
            record.windowStart = now
            record.count = 0
        }
        record.count += 1
        records[sessionID] = record
    }

    /// Drops sessions that have gone quiet for longer than `sessionTTL`, returning how many ended.
    ///
    /// A session is a bearer credential holding a slot under a fixed cap (4), and nothing removed one
    /// but an explicit `DELETE /mcp` — which a client that crashed, or was rebuilt underneath (see
    /// `FIELD-NOTES-2.md` F6), never sends. So a handful of dead clients could hold the table until a
    /// restart and refuse every new session with a phantom 429. This bounds that (`SECURITY-REVIEW.md`
    /// SR-3), and it is a *mutation* deliberately kept out of `policy(for:)`, which the validator calls
    /// as a pure read.
    @discardableResult
    public func reap(now: Date = Date()) -> Int {
        lock.lock(); defer { lock.unlock() }
        let before = records.count
        records = records.filter { now.timeIntervalSince($0.value.lastSeenAt) < sessionTTL }
        return before - records.count
    }

    /// Ends a session. Returns whether one was live, so a caller can answer 404 honestly rather than
    /// 200 for a session that never existed.
    @discardableResult
    public func end(_ sessionID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return records.removeValue(forKey: sessionID) != nil
    }

    /// The kill switch's half. Returns how many sessions were ended, because "it disconnected
    /// nothing" is a distinction the user deserves to see.
    @discardableResult
    public func endAll() -> Int {
        lock.lock(); defer { lock.unlock() }
        let ended = records.count
        records.removeAll()
        return ended
    }

    private func isOverLimit(_ record: Record, now: Date) -> Bool {
        // A stale window is not over its limit — it has not started counting yet. Computing this
        // without mutating keeps `policy(for:)` a read, so the validator's question never changes
        // the answer it is being asked about.
        guard now.timeIntervalSince(record.windowStart) < window else { return false }
        return record.count >= requestsPerMinute
    }
}

/// A live tier-2 session.
public struct HTTPSession: Sendable, Equatable {
    public var id: String
    public var createdAt: Date

    public init(id: String, createdAt: Date = Date()) {
        self.id = id
        self.createdAt = createdAt
    }
}
