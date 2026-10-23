import Foundation
import Testing

@testable import AgentSurface

@Suite("Agent HTTP boundary — credential, sessions, opt-in, discovery")
struct AgentHTTPBoundaryTests {

    // MARK: AgentToken

    @Test("a minted token is 256 bits, and two mints never collide")
    func minting() {
        let first = AgentToken.mint()
        let second = AgentToken.mint()

        #expect(first.hex.count == 64)
        #expect(first.hex.allSatisfy { $0.isHexDigit })
        #expect(first != second)
        #expect(first.authorizationHeader == "Bearer \(first.hex)")
    }

    @Test("a token never prints itself")
    func tokenIsRedacted() {
        let token = AgentToken.mint()
        let rendered = "\(token)"
        // The one accident that matters is `\(token)` reaching a log. Four characters are enough to
        // tell two tokens apart and not enough to reconstruct one.
        #expect(!rendered.contains(token.hex))
        #expect(rendered.contains(token.fingerprint))
        #expect(rendered.contains("redacted"))
    }

    // MARK: HTTPSessionTable

    @Test("sessions are created up to the cap and not past it")
    func sessionCap() {
        let table = HTTPSessionTable(maxSessions: 2)
        #expect(table.create() != nil)
        #expect(table.create() != nil)
        #expect(table.create() == nil)
        #expect(table.count == 2)
    }

    @Test("session ids are recognisable and unguessable")
    func sessionIDShape() throws {
        let table = HTTPSessionTable()
        let session = try #require(table.create())
        #expect(session.id.hasPrefix("ms_"))
        // 32 hex characters of the same CSPRNG as the token: a session id names a live client, so it
        // is a bearer credential too.
        #expect(session.id.count == 3 + 32)
        #expect(session.id.dropFirst(3).allSatisfy { $0.isHexDigit })
    }

    @Test("ending a session is reported truthfully")
    func ending() throws {
        let table = HTTPSessionTable()
        let session = try #require(table.create())
        #expect(table.end(session.id))
        #expect(!table.end(session.id), "ending a session twice must not claim success")
        #expect(!table.end("ms_nothing"), "an id that was never issued must not report success")
    }

    @Test("the rate limit is a per-session budget, and it rolls with the window")
    func rateLimit() throws {
        let start = Date()
        let table = HTTPSessionTable(requestsPerMinute: 3, window: 60)
        let session = try #require(table.create(now: start))

        for _ in 0..<3 { table.noteAcceptedRequest(sessionID: session.id, now: start) }
        #expect(table.policy(for: session.id, now: start).isRateLimited)

        // A different session has its own budget: one client's flood must not spend another's.
        let other = try #require(table.create(now: start))
        #expect(!table.policy(for: other.id, now: start).isRateLimited)

        // And the window rolls without any timer of ours.
        let later = start.addingTimeInterval(61)
        #expect(!table.policy(for: session.id, now: later).isRateLimited)
    }

    @Test("an unnamed request is never rate-limited, so a flood cannot spend a real client's budget")
    func unnamedIsNotRateLimited() {
        let table = HTTPSessionTable(requestsPerMinute: 1)
        #expect(!table.policy(for: nil).isRateLimited)
    }

    // MARK: session expiry (SR-3)

    /// A tier-2 session holds one of four slots and nothing used to release it but an explicit
    /// `DELETE`, which a crashed or rebuilt client never sends. The TTL is what bounds that.
    @Test("a session idle past the TTL is reaped, and frees its slot")
    func idleSessionsExpire() throws {
        let start = Date()
        let table = HTTPSessionTable(maxSessions: 1, sessionTTL: 60)
        let first = try #require(table.create(now: start))
        #expect(table.create(now: start) == nil, "the one slot is taken")

        #expect(table.reap(now: start.addingTimeInterval(61)) == 1, "the idle session is gone")
        #expect(table.liveSessionIDs.isEmpty)
        #expect(
            table.create(now: start.addingTimeInterval(61)) != nil,
            "and the slot is available again rather than showing a phantom 429"
        )
        #expect(first.id.count == 35, "sanity: the reaped session was a real one")
    }

    /// The other half, and the one that matters more: a session that keeps working is never reaped.
    /// Expiring a *live* client mid-run would be a worse failure than the leak this fixes.
    @Test("a session that keeps working is never reaped")
    func activeSessionsSurvive() throws {
        let start = Date()
        let table = HTTPSessionTable(sessionTTL: 60)
        let session = try #require(table.create(now: start))

        for tick in stride(from: 0.0, through: 300.0, by: 30.0) {
            let now = start.addingTimeInterval(tick)
            table.noteAcceptedRequest(sessionID: session.id, now: now)
            #expect(table.reap(now: now) == 0, "activity at t+\(tick)s must keep the session alive")
        }
        #expect(table.liveSessionIDs == [session.id])
    }

    /// Reaping is on the *idle* clock, not the age clock: a session that is used regularly lives
    /// arbitrarily long, which is what an agent doing real work needs.
    @Test("the TTL measures idleness, not age")
    func ttlMeasuresIdleness() throws {
        let start = Date()
        let table = HTTPSessionTable(sessionTTL: 60)
        let session = try #require(table.create(now: start))

        // Twenty minutes old, but touched every 30 s throughout.
        var now = start
        for _ in 0..<40 {
            now = now.addingTimeInterval(30)
            table.noteAcceptedRequest(sessionID: session.id, now: now)
            _ = table.reap(now: now)
        }
        #expect(now.timeIntervalSince(start) > 600, "the session is far older than the TTL")
        #expect(table.liveSessionIDs == [session.id], "and still alive, because it was never idle")
    }

    // MARK: AgentHTTPOptIn

    @Test("the port is off unless explicitly asked for")
    func optInDefaults() {
        #expect(!AgentHTTPOptIn.enabled(environment: [:], settingsEnabled: false))
        #expect(AgentHTTPOptIn.enabled(environment: [:], settingsEnabled: true))
        for on in ["1", "on", "yes", "true", "TRUE", " on "] {
            #expect(AgentHTTPOptIn.enabled(environment: ["CRAB_AGENT_HTTP": on]))
        }
        for off in ["0", "off", "no", "false"] {
            #expect(!AgentHTTPOptIn.enabled(environment: ["CRAB_AGENT_HTTP": off], settingsEnabled: true))
        }
    }

    @Test("an unrecognised value fails closed, because a typo must never expose a session")
    func optInFailsClosed() {
        for typo in ["ture", "enable", "2", "-1", "yes please"] {
            #expect(
                !AgentHTTPOptIn.enabled(environment: ["CRAB_AGENT_HTTP": typo], settingsEnabled: true),
                "\(typo) should not have enabled the listener"
            )
        }
    }

    @Test("a token override is accepted only in a shape that could survive a header")
    func tokenOverride() {
        #expect(AgentHTTPOptIn.tokenOverride(environment: [:]) == nil)
        #expect(AgentHTTPOptIn.tokenOverride(environment: ["CRAB_AGENT_HTTP_TOKEN": "  "]) == nil)
        #expect(AgentHTTPOptIn.tokenOverride(environment: ["CRAB_AGENT_HTTP_TOKEN": "has space"]) == nil)
        #expect(AgentHTTPOptIn.tokenOverride(environment: ["CRAB_AGENT_HTTP_TOKEN": "bär"]) == nil)
        #expect(AgentHTTPOptIn.tokenOverride(environment: ["CRAB_AGENT_HTTP_TOKEN": " abc123 "]) == "abc123")
    }

    // MARK: AgentSurfaceDiscovery

    @Test("a discovery file written before tier 2 existed still decodes")
    func oldDiscoveryFileDecodes() throws {
        // This is the whole reason the type decodes by hand: a client reading a file from an older
        // build must see "no HTTP endpoint", not "no browser".
        let json = """
        {
          "cdpAddress": "127.0.0.1",
          "cdpPort": 5555,
          "mcpSocketPath": "/tmp/agent.sock",
          "pid": 4242,
          "startedAt": "2026-01-02T03:04:05Z"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(AgentSurfaceDiscovery.self, from: Data(json.utf8))

        #expect(record.cdpPort == 5555)
        #expect(record.pid == 4242)
        #expect(record.agentHTTPPort == 0)
        #expect(record.agentHTTPListening == false)
        #expect(record.agentHTTPBaseURL == nil)
    }

    @Test("the HTTP base URL exists only while the listener is up")
    func httpBaseURLRequiresListening() {
        var record = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 1, mcpSocketPath: "/tmp/x.sock",
            agentHTTPAddress: "127.0.0.1", agentHTTPPort: 6000, agentHTTPListening: false,
            pid: 1, startedAt: Date()
        )
        // A port with the flag down is a door that is closed. Publishing a URL for it would send a
        // client to a port that answers nothing — the failure this record exists to prevent.
        #expect(record.agentHTTPBaseURL == nil)

        record.agentHTTPListening = true
        #expect(record.agentHTTPBaseURL == "http://127.0.0.1:6000")
    }

    @Test("the new fields survive a round-trip through the file")
    func discoveryRoundTrips() throws {
        let record = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 9999, mcpSocketPath: "/tmp/agent.sock",
            agentHTTPAddress: "127.0.0.1", agentHTTPPort: 6001, agentHTTPListening: true,
            pid: 77, startedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(AgentSurfaceDiscovery.self, from: data) == record)
    }

    @Test("the discovery file never carries the token")
    func discoveryFileHasNoSecret() throws {
        let record = AgentSurfaceDiscovery(
            cdpAddress: "", cdpPort: 0, mcpSocketPath: "/tmp/agent.sock",
            agentHTTPAddress: "127.0.0.1", agentHTTPPort: 6002, agentHTTPListening: true,
            pid: 1, startedAt: Date()
        )
        let data = try JSONEncoder().encode(record)
        let text = String(data: data, encoding: .utf8) ?? ""
        // §7 forbids persisting the token, and this file is readable by every process the user runs.
        // If a token is ever added here, that promise is broken in the one place it matters most.
        #expect(!text.lowercased().contains("token"))
        #expect(!text.lowercased().contains("bearer"))
        #expect(!text.lowercased().contains("authorization"))
    }
}
