import EngineBridge
import Foundation

/// Carries a page's literal-search answer back to the call that asked for it.
///
/// A sibling of ``CefTableRelay`` and ``CefElementHandlesRelay``, and for the same reason: the channel
/// is the page's **console**, the nonce discipline is the same, and the body is JSON — so this relay
/// applies **no cap**. The bounds are enforced by the page's script, which is the only place that can
/// stop collecting matches without producing a body that is not JSON: it stops at the caller's match
/// count or at the body budget, keeps counting the document's occurrences, and `truncated` then says
/// "there were more matches", which a caller can act on, rather than "the transport lost the end",
/// which it cannot.
///
/// The waiting is ``ConsoleReportRelay``, shared with the other console reads; this type only says
/// *what* a grep report is.
final class CefGrepRelay: @unchecked Sendable {
    /// The one relay, for the same reason the other reads are one: the channel is per browser and the
    /// reads are per process, so a tab finds its own report by nonce and there is nothing to partition by.
    static let shared = CefGrepRelay()

    private let relay = ConsoleReportRelay<EngineGrep, EngineGrep>()

    /// Declares a nonce as ours, **before** the page is asked to speak. See
    /// ``ConsoleReportRelay/expect(_:from:transform:)``.
    func expect(_ nonce: String, from owner: EngineTabID) {
        relay.expect(nonce, from: owner) { $0 }
    }

    /// Waits for the report, or until `timeout` elapses.
    func wait(for nonce: String, timeout: Duration) async -> EngineGrep? {
        await relay.wait(for: nonce, timeout: timeout)
    }

    /// Accepts a page's report, if it came from the tab this read was issued for.
    @discardableResult
    func deliver(_ report: EngineGrepReport, from owner: EngineTabID) -> Bool {
        relay.deliver(nonce: report.nonce, from: owner, value: report.grep)
    }

    /// Drops a read, releasing anything parked on it. Idempotent.
    func abandon(_ nonce: String) {
        relay.abandon(nonce)
    }
}
