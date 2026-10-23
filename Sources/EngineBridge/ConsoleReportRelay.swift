import Foundation

/// The parked-waiter machinery every console-channel read shares, **owner-scoped**.
///
/// The page-text read, the distilled read, the element read, the box re-read and the selector probe all
/// exchange the same way: declare a nonce **before** asking the page to speak, park a continuation, race
/// it against the timeout, and drop the entry the moment either side wins — a late report must find
/// nothing rather than resume a continuation that has already been resumed. Only *what* arrives differs,
/// so the machinery lives here once and each read owns one instance.
///
/// ### Why the owner, and not only the nonce (`SECURITY-REVIEW.md` SR-4)
///
/// The channel is the page's console, which any page can write to, so a report has to be recognisable
/// (a sentinel) and matched to a read (a nonce). CEF delivers the callback to the browser that logged it,
/// so the *delivery* is already per-tab; but the *matching* used to be process-global and keyed on the
/// nonce alone, which left the cross-tab guarantee resting entirely on the nonce being unguessable. The
/// owner is a second factor: a report is accepted only when it arrives from the tab the read was issued
/// for, even if the nonce matches. This is the fix the review described, and it is here — above the CEF
/// boundary — rather than inside `CefEngine` because the matching has to be reachable by a test target
/// that does not link CEF (`SECURITY-REVIEW.md` SR-4; the reason it waited).
///
/// ### Why a transform
///
/// The page-text read caps bytes on arrival — a prefix of a string is still a string — while a JSON-bodied
/// read must accept its report whole, because a body cut in transit is not JSON at all. Rather than keep a
/// second copy of this table for the one read that caps, the caller hands a transform at `expect` time and
/// the cap runs here, at delivery, where the stored answer is bounded.
public final class ConsoleReportRelay<Arriving: Sendable, Delivered: Sendable>: @unchecked Sendable {
    /// One outstanding read.
    private struct Pending {
        /// The tab this read was issued for. A report from any other tab is dropped even when its nonce
        /// matches (`SECURITY-REVIEW.md` SR-4).
        let owner: EngineTabID
        /// Turns an arriving body into the value a waiter receives. Identity for a JSON-bodied read; a
        /// byte cap for the page-text read.
        let transform: @Sendable (Arriving) -> Delivered
        /// Set when a waiter is parked. `nil` means the report arrived first.
        var continuation: CheckedContinuation<Delivered?, Never>?
        /// The transformed value, when the report arrived before the waiter parked.
        var answer: Delivered?
        var hasDelivered = false
    }

    private let lock = NSLock()
    private var pending: [String: Pending] = [:]

    public init() {}

    // MARK: Asking

    /// Declares a nonce as ours, **before** the page is asked to speak.
    ///
    /// The order is not incidental: a report can arrive the instant the script runs, and a relay that
    /// only started listening afterwards would drop the first report it ever received — the fastest page,
    /// i.e. the small one an agent is most likely to be reading.
    public func expect(
        _ nonce: String,
        from owner: EngineTabID,
        transform: @escaping @Sendable (Arriving) -> Delivered
    ) {
        lock.lock()
        pending[nonce] = Pending(owner: owner, transform: transform)
        lock.unlock()
    }

    /// Waits for the report, or until `timeout` elapses.
    ///
    /// The timeout races the parked continuation rather than being checked after the fact, because the
    /// failure being guarded against is an awaiter that *never* resumes, and nothing after the wait can
    /// rescue that.
    public func wait(for nonce: String, timeout: Duration) async -> Delivered? {
        await withTaskGroup(of: Delivered?.self) { group in
            group.addTask { await self.park(nonce) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            // Whoever lost the race leaves nothing behind: the parked continuation is released with
            // `nil` so the group can finish, and the entry is gone so a late report is dropped rather
            // than resuming a continuation twice.
            abandon(nonce)
            return first
        }
    }

    /// Drops a read, releasing anything parked on it. Idempotent.
    public func abandon(_ nonce: String) {
        lock.lock()
        let entry = pending.removeValue(forKey: nonce)
        lock.unlock()
        entry?.continuation?.resume(returning: nil)
    }

    /// Parks until the report arrives — or resumes immediately if it already did.
    private func park(_ nonce: String) async -> Delivered? {
        await withCheckedContinuation { continuation in
            lock.lock()
            guard var entry = pending[nonce] else {
                // Already abandoned: the timeout won. Nothing to wait for.
                lock.unlock()
                continuation.resume(returning: nil)
                return
            }
            if entry.hasDelivered {
                pending.removeValue(forKey: nonce)
                lock.unlock()
                continuation.resume(returning: entry.answer)
                return
            }
            entry.continuation = continuation
            pending[nonce] = entry
            lock.unlock()
        }
    }

    // MARK: Answering

    /// Accepts a page's report. Returns whether it belonged to a read this tab owns.
    ///
    /// A `false` here is the interesting case, and it has two shapes: a nonce we never issued (a stale
    /// script or a page probing), or a nonce we did issue but reported by a **different tab** — the SR-4
    /// case the owner exists for. Both are answered the same way: the report is dropped and no waiter is
    /// touched, so the pending read survives for its real answer.
    @discardableResult
    public func deliver(nonce: String, from owner: EngineTabID, value: Arriving) -> Bool {
        lock.lock()
        // The owner check is the whole of SR-4: the nonce alone is the first factor, the tab it arrived
        // from is the second, and a mismatch drops the report rather than resuming somebody's read.
        guard var entry = pending[nonce], entry.owner == owner else {
            lock.unlock()
            return false
        }
        let answer = entry.transform(value)
        if let continuation = entry.continuation {
            pending.removeValue(forKey: nonce)
            lock.unlock()
            continuation.resume(returning: answer)
            return true
        }
        entry.answer = answer
        entry.hasDelivered = true
        pending[nonce] = entry
        lock.unlock()
        return true
    }
}
