import EngineBridge
import Foundation

/// Carries a page's answer about its own scroll position back to the read that asked.
///
/// A sibling of ``CefElementBoxRelay`` and for the same reason: the channel is the page's **console**,
/// the nonce discipline is the same, and the body is JSON — so this relay applies no cap and imposes
/// no bound. The answer is six numbers, so there is nothing to truncate.
///
/// It exists separately from the box relay because it answers a different question: a box is where one
/// element is, while this is where the document's own scroll is. A caller comparing the two can tell a
/// scroll that moved the document from one an inner scroller absorbed.
final class CefScrollPositionRelay: @unchecked Sendable {
    /// The one relay, for the same reason the other ones are one: the channel is per browser and the
    /// reads are per process, so a tab finds its own report by nonce and there is nothing to partition by.
    static let shared = CefScrollPositionRelay()

    private let relay = ConsoleReportRelay<EngineScrollPosition, EngineScrollPosition>()

    /// Declares a nonce as ours, **before** the page is asked to speak. See
    /// ``ConsoleReportRelay/expect(_:from:transform:)``.
    func expect(_ nonce: String, from owner: EngineTabID) {
        relay.expect(nonce, from: owner) { $0 }
    }

    /// Waits for the report, or until `timeout` elapses. `nil` means the page did not answer.
    func wait(for nonce: String, timeout: Duration) async -> EngineScrollPosition? {
        await relay.wait(for: nonce, timeout: timeout)
    }

    /// Accepts a page's report, if it came from the tab this read was issued for.
    @discardableResult
    func deliver(_ report: EngineScrollPositionReport, from owner: EngineTabID) -> Bool {
        relay.deliver(nonce: report.nonce, from: owner, value: report.position)
    }

    /// Drops a read, releasing anything parked on it. Idempotent.
    func abandon(_ nonce: String) {
        relay.abandon(nonce)
    }
}
