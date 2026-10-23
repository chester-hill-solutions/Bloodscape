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
/// that difference is the whole reason for a separate relay rather than a flag:
///
///   * The page-text relay caps **bytes**, which is right for text — a prefix of a string is still a
///     string, and the page reports its own total so a caller can tell a prefix from a short page.
///   * The same cap is **wrong for JSON**: truncating a JSON body yields invalid JSON, and a caller
///     cannot tell a half-parsed report from a short page. So the distilled-DOM *script* enforces the
///     bound (a node budget) and reports `nodeCount`/`isTruncated` inside a body that is complete or
///     absent. This relay therefore accepts the report **whole** — it has no cap to apply, because
///     there is no safe place to apply one.
///
/// The waiting is not written here; it is ``ConsoleReportRelay``, shared with every other console read so
/// the timeout-versus-report race — and the owner check that makes a report belong to *this* tab
/// (`SECURITY-REVIEW.md` SR-4) — exist once. This type only says *what* a distilled report is.
final class CefDistilledDOMRelay: @unchecked Sendable {
    /// The one relay, for the same reason the page-text relay is one: the channel is per browser and the
    /// reads are per process, so a tab finds its own report by nonce and there is nothing to partition by.
    static let shared = CefDistilledDOMRelay()

    private let relay = ConsoleReportRelay<EngineDistilledDOM, EngineDistilledDOM>()

    /// Declares a nonce as ours, **before** the page is asked to speak. See
    /// ``ConsoleReportRelay/expect(_:from:transform:)``.
    func expect(_ nonce: String, from owner: EngineTabID) {
        relay.expect(nonce, from: owner) { $0 }
    }

    /// Waits for the report, or until `timeout` elapses.
    func wait(for nonce: String, timeout: Duration) async -> EngineDistilledDOM? {
        await relay.wait(for: nonce, timeout: timeout)
    }

    /// Accepts a page's report, if it came from the tab this read was issued for.
    @discardableResult
    func deliver(_ report: EngineDistilledDOMReport, from owner: EngineTabID) -> Bool {
        relay.deliver(nonce: report.nonce, from: owner, value: report.dom)
    }

    /// Drops a read, releasing anything parked on it. Idempotent.
    func abandon(_ nonce: String) {
        relay.abandon(nonce)
    }
}
