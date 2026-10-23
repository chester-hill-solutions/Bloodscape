import EngineBridge
import Foundation

/// Carries a page's answer about **one** element's current box back to the call that asked for it.
///
/// A sibling of ``CefElementHandlesRelay`` and for the same reason: the channel is the page's
/// **console**, the nonce discipline is the same, and the body is JSON — so this relay applies **no
/// cap** and imposes no bound. There is nothing to bound here anyway: the answer is about a single
/// element, so the script cannot truncate it and this relay has no `is_truncated` to carry.
///
/// The value it delivers is an ``EngineElementBoxSlot`` rather than the decoded report, so "the page
/// found nothing for this handle" stays distinguishable from "the page never answered" all the way back
/// to the caller — the first is a slot with `found == false`, the second is the `nil` a timeout returns.
///
/// The waiting is ``ConsoleReportRelay``, shared with the other console reads; this type only says
/// *what* a box report is.
final class CefElementBoxRelay: @unchecked Sendable {
    /// The one relay, for the same reason the other three are one: the channel is per browser and the
    /// reads are per process, so a tab finds its own report by nonce and there is nothing to partition by.
    static let shared = CefElementBoxRelay()

    private let relay = ConsoleReportRelay<EngineElementBoxSlot, EngineElementBoxSlot>()

    /// Declares a nonce as ours, **before** the page is asked to speak. See
    /// ``ConsoleReportRelay/expect(_:from:transform:)``.
    func expect(_ nonce: String, from owner: EngineTabID) {
        relay.expect(nonce, from: owner) { $0 }
    }

    /// Waits for the report, or until `timeout` elapses. `nil` means the page never answered.
    func wait(for nonce: String, timeout: Duration) async -> EngineElementBoxSlot? {
        await relay.wait(for: nonce, timeout: timeout)
    }

    /// Accepts a page's report, if it came from the tab this read was issued for.
    @discardableResult
    func deliver(_ report: EngineElementBoxReport, from owner: EngineTabID) -> Bool {
        relay.deliver(nonce: report.nonce, from: owner, value: report.slot)
    }

    /// Drops a read, releasing anything parked on it. Idempotent.
    func abandon(_ nonce: String) {
        relay.abandon(nonce)
    }
}
