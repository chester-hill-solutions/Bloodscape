import Foundation

/// The parked-waiter machinery every console-channel read shares.
///
/// The page-text read, the distilled read and the element read all exchange the same way: declare a
/// nonce **before** asking the page to speak, park a continuation, race it against the timeout, and drop
/// the entry the moment either side wins — a late report must find nothing rather than resume a
/// continuation that has already been resumed. Only the *body* type differs, so the machinery lives here
/// once and each read owns one instance rather than each read re-implementing it.
///
/// The failure it guards against is one, and it is the reason every wait ends: an awaiter that never
/// resumes. A read whose page never answers, has no page at all, or throws is released by its timeout,
/// with the entry removed at the same moment.
///
/// There is no cap here, only in ``CefPageTextRelay``, and that is the decision: a byte cap is safe for
/// text and corrupting for JSON, so a JSON-bodied read is bounded by the page's script instead and this
/// relay accepts the body whole.
final class CefConsoleReportRelay<Value: Sendable>: @unchecked Sendable {
    /// One outstanding read.
    private struct Pending {
        /// Set when a waiter is parked. `nil` means the report arrived first.
        var continuation: CheckedContinuation<Value?, Never>?
        /// The value, when the report arrived before the waiter parked.
        var answer: Value?
        var hasDelivered = false
    }

    private let lock = NSLock()
    private var pending: [String: Pending] = [:]

    // MARK: Asking

    /// Declares a nonce as ours, **before** the page is asked to speak.
    ///
    /// The order is not incidental: a report can arrive the instant the script runs, and a relay that
    /// only started listening afterwards would drop the first report it ever received — the fastest page,
    /// i.e. the small one an agent is most likely to be reading.
    func expect(_ nonce: String) {
        lock.lock()
        pending[nonce] = Pending()
        lock.unlock()
    }

    /// Waits for the report, or until `timeout` elapses.
    ///
    /// The timeout races the parked continuation rather than being checked after the fact, because the
    /// failure being guarded against is an awaiter that *never* resumes, and nothing after the wait can
    /// rescue that.
    func wait(for nonce: String, timeout: Duration) async -> Value? {
        await withTaskGroup(of: Value?.self) { group in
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
    func abandon(_ nonce: String) {
        lock.lock()
        let entry = pending.removeValue(forKey: nonce)
        lock.unlock()
        entry?.continuation?.resume(returning: nil)
    }

    /// Parks until the report arrives — or resumes immediately if it already did.
    private func park(_ nonce: String) async -> Value? {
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

    /// Accepts a page's report. Returns whether its nonce was one we minted.
    ///
    /// A `false` here is the interesting case: something logged a report for a nonce we never issued,
    /// which is either a stale script or a page probing. Both are answered the same way — the report is
    /// dropped and no waiter is touched.
    @discardableResult
    func deliver(nonce: String, value: Value) -> Bool {
        lock.lock()
        guard var entry = pending[nonce] else {
            lock.unlock()
            return false
        }
        if let continuation = entry.continuation {
            pending.removeValue(forKey: nonce)
            lock.unlock()
            continuation.resume(returning: value)
            return true
        }
        entry.answer = value
        entry.hasDelivered = true
        pending[nonce] = entry
        lock.unlock()
        return true
    }
}
