import EngineBridge
import Foundation

/// Carries a page's answer about what a selector currently matches back to the probe that asked.
///
/// A sibling of ``CefElementBoxRelay`` and for the same reason: the channel is the page's **console**,
/// the nonce discipline is the same, and the body is JSON — so this relay applies **no cap** and imposes
/// no bound. There is nothing to bound here anyway: the answer is about a single selector, so the script
/// cannot truncate it and this relay has no `is_truncated` to carry.
///
/// It exists separately from the box relay because a *wait* asks this question repeatedly, one probe at a
/// time, and the caller owns the budget across those probes rather than any one of them: `nil` here is
/// "this probe was not answered", which the wait reports as "the page never answered", never as "the
/// selector matched nothing".
///
/// The waiting is ``ConsoleReportRelay``, shared with every console read; this type only says *what* a
/// selector report is.
final class CefSelectorMatchRelay: @unchecked Sendable {
    /// The one relay, for the same reason the other four are one: the channel is per browser and the reads
    /// are per process, so a tab finds its own report by nonce and there is nothing to partition by.
    static let shared = CefSelectorMatchRelay()

    private let relay = ConsoleReportRelay<EngineSelectorMatch, EngineSelectorMatch>()

    /// Declares a nonce as ours, **before** the page is asked to speak. See
    /// ``ConsoleReportRelay/expect(_:from:transform:)``.
    func expect(_ nonce: String, from owner: EngineTabID) {
        relay.expect(nonce, from: owner) { $0 }
    }

    /// Waits for the report, or until `timeout` elapses. `nil` means the page did not answer this probe.
    func wait(for nonce: String, timeout: Duration) async -> EngineSelectorMatchReport? {
        guard let match = await relay.wait(for: nonce, timeout: timeout) else { return nil }
        return EngineSelectorMatchReport(nonce: nonce, match: match)
    }

    /// Accepts a page's report, if it came from the tab this probe was issued for.
    @discardableResult
    func deliver(_ report: EngineSelectorMatchReport, from owner: EngineTabID) -> Bool {
        relay.deliver(nonce: report.nonce, from: owner, value: report.match)
    }

    /// Drops a probe, releasing anything parked on it. Idempotent.
    func abandon(_ nonce: String) {
        relay.abandon(nonce)
    }
}
