import EngineBridge
import Foundation

/// Carries a page's addressable-element list back to the call that asked for it.
///
/// A sibling of ``CefDistilledDOMRelay`` and for the same reason: the channel is the page's **console**,
/// the nonce discipline is the same, and the body is JSON — so this relay applies **no cap**. The bound
/// (`maxHandles`) is enforced by the page's script, which is the only place that can stop walking the
/// DOM without producing a body that is not JSON; `is_truncated` then says "there were more elements",
/// which a caller can act on, rather than "the transport lost the end", which it cannot.
///
/// The waiting is ``CefConsoleReportRelay``, shared with the distilled read; this type only says *what*
/// an element report is.
final class CefElementHandlesRelay: @unchecked Sendable {
    /// The one relay, for the same reason the other two are one: the channel is per browser and the
    /// reads are per process, so a tab finds its own report by nonce and there is nothing to partition by.
    static let shared = CefElementHandlesRelay()

    private let relay = CefConsoleReportRelay<EngineElementHandles>()

    /// Declares a nonce as ours, **before** the page is asked to speak. See
    /// ``CefConsoleReportRelay/expect(_:)``.
    func expect(_ nonce: String) {
        relay.expect(nonce)
    }

    /// Waits for the report, or until `timeout` elapses.
    func wait(for nonce: String, timeout: Duration) async -> EngineElementHandles? {
        await relay.wait(for: nonce, timeout: timeout)
    }

    /// Accepts a page's report. Returns whether its nonce was one we minted.
    @discardableResult
    func deliver(_ report: EngineElementHandlesReport) -> Bool {
        relay.deliver(nonce: report.nonce, value: report.handles)
    }

    /// Drops a read, releasing anything parked on it. Idempotent.
    func abandon(_ nonce: String) {
        relay.abandon(nonce)
    }
}
