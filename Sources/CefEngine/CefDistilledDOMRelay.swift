import EngineBridge
import Foundation

/// Carries a page's distilled DOM back to the call that asked for it.
///
/// ### Why this is a sibling of ``CefPageTextRelay``, not a mode of it
///
/// The channel is the same one — the page's **console**, which CEF hands to
/// `didReceiveConsoleMessage` per browser and in any request context — and the nonce discipline is the
/// same: the callback arrives on the browser that logged it, so routing is *structural*, and the nonce
/// then separates the read in flight from a stale or invented report. What differs is the **cap**, and
/// that difference is the whole reason for a second relay rather than a flag:
///
///   * The page-text relay caps **bytes**, which is right for text — a prefix of a string is still a
///     string, and the page reports its own total so a caller can tell a prefix from a short page.
///   * The same cap is **wrong for JSON**: truncating a JSON body yields invalid JSON, and a caller
///     cannot tell a half-parsed report from a short page. So the distilled-DOM *script* enforces the
///     bound (a node budget) and reports `nodeCount`/`isTruncated` inside a body that is complete or
///     absent. This relay therefore accepts the report **whole** — it has no cap to apply, because
///     there is no safe place to apply one.
///
/// ### Every wait ends
///
/// A read whose page never answers, has no page at all, or throws is released by its timeout, with the
/// entry removed at the same moment — a late report must find nothing rather than resume a continuation
/// that has already been resumed. This is the same race handling as the page-text relay, deliberately:
/// the failure it guards against (an awaiter that never resumes) is the same failure.
final class CefDistilledDOMRelay: @unchecked Sendable {
    /// The one relay, for the same reason the page-text relay is one: the channel is per browser and the
    /// reads are per process, so a tab finds its own report by nonce and there is nothing to partition by.
    static let shared = CefDistilledDOMRelay()

    /// One outstanding read.
    private struct Pending {
        /// Set when a waiter is parked. `nil` means the report arrived first.
        var continuation: CheckedContinuation<EngineDistilledDOM?, Never>?
        /// The report, when it arrived before the waiter parked.
        var answer: EngineDistilledDOM?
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
    func wait(for nonce: String, timeout: Duration) async -> EngineDistilledDOM? {
        await withTaskGroup(of: EngineDistilledDOM?.self) { group in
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
    private func park(_ nonce: String) async -> EngineDistilledDOM? {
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
    func deliver(_ report: EngineDistilledDOMReport) -> Bool {
        lock.lock()
        guard var entry = pending[report.nonce] else {
            lock.unlock()
            return false
        }
        // No cap here, and that is the decision recorded at the top of this file: the body is JSON, the
        // script already bounded it by node count, and truncating it would produce something that is not
        // JSON at all.
        if let continuation = entry.continuation {
            pending.removeValue(forKey: report.nonce)
            lock.unlock()
            continuation.resume(returning: report.dom)
            return true
        }
        entry.answer = report.dom
        entry.hasDelivered = true
        pending[report.nonce] = entry
        lock.unlock()
        return true
    }
}
