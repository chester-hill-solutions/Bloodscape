import EngineBridge
import Foundation

/// The live agent sessions, and the capabilities a person has approved into each one.
///
/// ### Why a registry, when the surface already mints a grant per call
///
/// Until the human-in-the-loop pass, a grant was **stateless**: `AgentSurfaceHost.sessionGrant` built
/// the same `acting` value on every call, because there was nothing a person could approve that would
/// change it. `request_permission` changes that. An approval is a fact about *this session* — it must
/// outlive the call that asked for it and must not leak to another session — so there has to be a
/// place that holds it, keyed by the transport's session id.
///
/// ### Why the session is also the thing the person sees
///
/// The activity seam names a session in every in-flight action and every entry, and the UI needs a
/// stable id plus a human name to show. The same registry is therefore the single source of truth for
/// "which sessions are live, what are they called, and what may each do" — one table rather than a
/// session list here and an approval map there, which is exactly the kind of drift this codebase keeps
/// finding.
///
/// `@unchecked Sendable` with an `NSLock`, because it is genuinely shared: a tier-2 listener serves up
/// to four sessions on concurrent connection threads, and a session's approval can be written by one
/// connection while another reads its grant. The lock is the synchronisation, so the type is safe
/// rather than merely declared safe.
final class AgentSessionRegistry: @unchecked Sendable {

    /// One live session.
    struct Session: Sendable, Equatable {
        var id: String
        var name: String
        var profileID: EngineProfileID
        var startedAt: Date
        var transport: SessionGrant.Transport
        /// True for a session accepted on the read-only socket. Its grant is ``SessionGrant/observer``
        /// and it can never become a writer: the flag is fixed at accept, not chosen by the client.
        var readOnly: Bool = false
    }

    private let lock = NSLock()
    private var records: [String: Session] = [:]

    /// Approvals kept **beside** the visible records rather than inside them.
    ///
    /// The two lifetimes are almost the same but not quite, and conflating them was a bug: a tool call
    /// can arrive on a connection before `initialize` (a non-conforming client, or a test driving the
    /// call path directly), and an approval must still be remembered for that connection. Keeping the
    /// approvals separate also means an approval can never *create* a session the person can see — the
    /// visibility rule stays "opened at initialize" — while `close` still clears both, so an approval
    /// can never outlive the connection it was given for.
    private var approvals: [String: Set<SessionGrant.Capability>] = [:]
    /// CaMeL-lite (§12): page values each session has read, keyed like approvals.
    /// In-memory only, bounded per session, cleared on `close` — never persisted.
    private var pageValues: [String: Set<String>] = [:]

    /// A session id that is stable for a connection and unguessable, so one session cannot name
    /// another's approvals. Prefixed `as_` (agent session) so it is recognisable and cannot collide
    /// with a tab (`si_`/`tb_`), space (`sp_`) or HTTP session (`ms_`) id.
    static func mintID() -> String {
        "as_" + String(AgentToken.mint().hex.prefix(32))
    }

    /// Records a session as open. Returns `false` when it already was, so a client that re-sends
    /// `initialize` does not make the person see a second session appear for the same connection.
    func open(id: String, name: String, profileID: EngineProfileID, startedAt: Date,
              transport: SessionGrant.Transport = .stdio, readOnly: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard records[id] == nil else { return false }
        records[id] = Session(
            id: id,
            name: name,
            profileID: profileID,
            startedAt: startedAt,
            transport: transport,
            readOnly: readOnly
        )
        return true
    }

    /// Removes a session, returning what was removed so the caller can report its close exactly once.
    /// Both the visible record and every approval it held go: a capability must never outlive the
    /// connection it was approved for.
    @discardableResult
    func close(id: String) -> Session? {
        lock.lock(); defer { lock.unlock() }
        approvals.removeValue(forKey: id)
        pageValues.removeValue(forKey: id)
        return records.removeValue(forKey: id)
    }

    /// Records an approval for a session. Kept even for a session that has not `initialize`d yet,
    /// because a call may arrive first; `close` is what bounds its life, and it is called for every
    /// connection that ends.
    func approve(_ capability: SessionGrant.Capability, for id: String) {
        lock.lock(); defer { lock.unlock() }
        approvals[id, default: []].insert(capability)
    }

    /// The capabilities approved into a session, or none for an id this table has never seen. An
    /// unknown id answers with the empty set rather than failing, because the base grant is still the
    /// thing a call is judged against and an unregistered connection has simply approved nothing.
    func approvedCapabilities(for id: String) -> Set<SessionGrant.Capability> {
        lock.lock(); defer { lock.unlock() }
        return approvals[id] ?? []
    }

    /// Record page values read from `pageContent` results for one session,
    /// capped at `maxValues` entries (newest kept). Clearing happens on close.
    func recordPageValues(_ values: Set<String>, for id: String) {
        lock.lock(); defer { lock.unlock() }
        guard !values.isEmpty else { return }
        var set = pageValues[id, default: []]
        set.formUnion(values)
        pageValues[id] = Set(set.prefix(PageValueExtractor.maxValues))
    }

    /// Whether `value` appeared in this session's page reads.
    func isDerived(_ value: String, for id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return pageValues[id]?.contains(value) == true
    }

    /// The derived values across these argument keys, for the CaMeL-lite check.
    func derivedKeys(in arguments: [String: String], for id: String, keys: [String]) -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard let values = pageValues[id] else { return [] }
        return keys.filter { key in
            guard let value = arguments[key] else { return false }
            return values.contains(value)
        }
    }

    func isOpen(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return records[id] != nil
    }

    func session(for id: String) -> Session? {
        lock.lock(); defer { lock.unlock() }
        return records[id]
    }

    /// Every live session, in no particular order. The status sidecar sorts its own copy by connect
    /// time; the registry does not promise an order because nothing else needs one.
    func allSessions() -> [Session] {
        lock.lock(); defer { lock.unlock() }
        return Array(records.values)
    }

    /// Every live session scoped to one agent profile.
    ///
    /// This is what turns an event into a delivery list: the profile boundary is already recorded per
    /// session, so routing does not need a second notion of "which sessions are on which profile" —
    /// the registry that opened them is the same table that answers.
    func openSessionIDs(matching profileID: EngineProfileID) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return records.values.filter { $0.profileID == profileID }.map(\.id)
    }
}
