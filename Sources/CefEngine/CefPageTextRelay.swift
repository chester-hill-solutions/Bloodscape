import EngineBridge
import Foundation

/// Carries a page's text back to the call that asked for it.
///
/// ### Why this exists, and why it is not the JS bridge
///
/// The settled plan for the read verb was CefSwift's JS bridge (`window.cefSwift.invoke` →
/// `cefswift://bridge/<name>`), and it was measured in this build to be **unusable for our tabs**:
///
///   * the bridge registers its scheme handler with the *global* factory function
///     (`CefRuntime.swift:222`), while our tabs are created with a per-profile
///     `cef_request_context_t` (`CefProfile.swift:128`);
///   * CEF does not lend a global factory to a custom request context, so the scheme is unreachable
///     from any page of ours. Measured, both ways, in one run: the same
///     `fetch('cefswift://bridge/crab_reportPage', …)` returns **200** from a page created in the
///     global context and **`TypeError: Failed to fetch`** from a tab of ours.
///
/// The two other routes are closed as well. `cef_frame_t.get_text` exists in the C API but is
/// unreachable — `CefBrowser.raw` and `withMainFrame` are `private`, and `cef_string_visitor_t` has no
/// Swift wrapper — so reaching it would mean patching a dependency, which is re-resolved away. CDP
/// would work but is **off by default** by design (`AGENT-SURFACE.md` §7), and a verb that only
/// answers when an opt-in is on is a verb that fails for everyone who did not opt in.
///
/// So the transport is a channel that *every* request context has: the page's **console**. CEF hands
/// `console.log` to the browser-client callback `didReceiveConsoleMessage` — per browser, in any
/// request context, needing no scheme and no fetch — and the tab that owns the browser is the tab the
/// report came from.
///
/// ### A nonce, *and* the browser's own identity
///
/// The channel is one a page can write to itself, so a report has to be recognisable
/// (``EnginePageTextReport/sentinel``) and matched to a read (the nonce). What makes the pair sound is
/// that they do different jobs: the callback arrives on the browser that logged it, so **routing is
/// structural** — a page cannot make its text answer *another tab's* read, because the callback never
/// leaves its own tab — and the nonce then separates the read in flight from a stale report or one a
/// page invented. Either alone would be weaker: a nonce without per-browser delivery would rest
/// entirely on the nonce being unguessable, and per-browser delivery without a nonce could not tell
/// our report from the page's own console noise.
///
/// ### The cap is applied twice, and every wait ends
///
/// The injected script slices the text before sending it, and ``deliver(_:)`` caps what it *accepts*
/// as well. The second is the one that is load-bearing: the script is ours, the body is the page's.
/// And a read whose page never answers, has no page at all, or throws is released by its timeout, with
/// the entry removed at the same moment — a late report must find nothing rather than resume a
/// continuation that has already been resumed.
final class CefPageTextRelay: @unchecked Sendable {
    /// The one relay, because the channel is per browser and the reads are per process: a tab finds
    /// its own report by nonce, so there is nothing to partition by tab and no reason to.
    static let shared = CefPageTextRelay()

    /// One outstanding read.
    private struct Pending {
        /// The caller's cap, in UTF-8 bytes.
        ///
        /// The page is asked for one more *character* than this, and a character is never fewer than a
        /// byte, so a report longer than this budget is proof the page had more to give.
        let maxBytes: Int
        /// Set when a waiter is parked. `nil` means the report arrived first.
        var continuation: CheckedContinuation<EnginePageText?, Never>?
        /// The capped report, when it arrived before the waiter parked.
        var answer: EnginePageTextReport?
        var hasDelivered = false

        /// The most we will store. One byte over the budget, for the truncation test.
        var acceptBytes: Int { maxBytes + 1 }
    }

    private let lock = NSLock()
    private var pending: [String: Pending] = [:]

    // MARK: Asking

    /// Declares a nonce as ours, **before** the page is asked to speak.
    ///
    /// The order is not incidental: a report can arrive the instant the script runs, and a relay that
    /// only started listening afterwards would drop the first report it ever received — which would be
    /// the fastest page, i.e. the small one an agent is most likely to be reading.
    func expect(_ nonce: String, maxBytes: Int) {
        lock.lock()
        pending[nonce] = Pending(maxBytes: maxBytes)
        lock.unlock()
    }

    /// Waits for the report, or until `timeout` elapses.
    ///
    /// The timeout races the parked continuation rather than being checked after the fact, because the
    /// failure being guarded against is an awaiter that *never* resumes — and nothing after the wait
    /// can rescue that.
    func wait(for nonce: String, timeout: Duration) async -> EnginePageText? {
        await withTaskGroup(of: EnginePageText?.self) { group in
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
    private func park(_ nonce: String) async -> EnginePageText? {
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
                continuation.resume(returning: entry.answer?.result(maxBytes: entry.maxBytes))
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
    /// which is either a stale script or a page probing. Both are answered the same way — the text is
    /// dropped and no waiter is touched.
    @discardableResult
    func deliver(_ report: EnginePageTextReport) -> Bool {
        lock.lock()
        guard var entry = pending[report.nonce] else {
            lock.unlock()
            return false
        }
        // The body is the page's, so the cap is enforced here too. A page may send a megabyte for an
        // 8 kB read, and only this cap is one we control.
        let capped = report.text.utf8.count > entry.acceptBytes
            ? EnginePageTextReport.capByBytes(report.text, maxBytes: entry.acceptBytes)
            : report.text
        let answer = EnginePageTextReport(
            nonce: report.nonce,
            totalBytes: report.totalBytes,
            text: capped
        )

        if let continuation = entry.continuation {
            pending.removeValue(forKey: report.nonce)
            lock.unlock()
            continuation.resume(returning: answer.result(maxBytes: entry.maxBytes))
            return true
        }
        entry.answer = answer
        entry.hasDelivered = true
        pending[report.nonce] = entry
        lock.unlock()
        return true
    }
}
