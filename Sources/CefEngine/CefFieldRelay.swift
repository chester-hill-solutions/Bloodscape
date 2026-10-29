import EngineBridge
import Foundation

/// Carries a page's answer about one form field back to the read that asked.
///
/// A sibling of ``CefSelectorMatchRelay``: the channel is the page's console, the nonce discipline is
/// the same, and the body is JSON. The difference is what the body means — a field's value, tag and
/// state — and that the page, not the caller, decides whether the selector matched nothing, matched
/// several elements, or named a field that must not be read.
final class CefFieldRelay: @unchecked Sendable {
    static let shared = CefFieldRelay()

    private let relay = ConsoleReportRelay<EngineFieldReport, EngineFieldReport>()

    func expect(_ nonce: String, from owner: EngineTabID) {
        relay.expect(nonce, from: owner) { $0 }
    }

    func wait(for nonce: String, timeout: Duration) async -> EngineFieldReport? {
        await relay.wait(for: nonce, timeout: timeout)
    }

    @discardableResult
    func deliver(_ report: EngineFieldReport, nonce: String, from owner: EngineTabID) -> Bool {
        relay.deliver(nonce: nonce, from: owner, value: report)
    }

    func abandon(_ nonce: String) {
        relay.abandon(nonce)
    }
}

/// The write half of the same channel. Kept separate so a read and a write in flight cannot be
/// confused by a shared nonce table; both are owner-scoped for the same SR-4 reason.
final class CefFieldWriteRelay: @unchecked Sendable {
    static let shared = CefFieldWriteRelay()

    private let relay = ConsoleReportRelay<EngineFieldWriteReport, EngineFieldWriteReport>()

    func expect(_ nonce: String, from owner: EngineTabID) {
        relay.expect(nonce, from: owner) { $0 }
    }

    func wait(for nonce: String, timeout: Duration) async -> EngineFieldWriteReport? {
        await relay.wait(for: nonce, timeout: timeout)
    }

    @discardableResult
    func deliver(_ report: EngineFieldWriteReport, nonce: String, from owner: EngineTabID) -> Bool {
        relay.deliver(nonce: nonce, from: owner, value: report)
    }

    func abandon(_ nonce: String) {
        relay.abandon(nonce)
    }
}

/// Carries a parent document's answer about where one of its child frames sits.
final class CefFrameOffsetRelay: @unchecked Sendable {
    static let shared = CefFrameOffsetRelay()

    private let relay = ConsoleReportRelay<EngineFrameOffsetReport, EngineFrameOffsetReport>()

    func expect(_ nonce: String, from owner: EngineTabID) {
        relay.expect(nonce, from: owner) { $0 }
    }

    func wait(for nonce: String, timeout: Duration) async -> EngineFrameOffsetReport? {
        await relay.wait(for: nonce, timeout: timeout)
    }

    @discardableResult
    func deliver(_ report: EngineFrameOffsetReport, from owner: EngineTabID) -> Bool {
        relay.deliver(nonce: report.nonce, from: owner, value: report)
    }

    func abandon(_ nonce: String) {
        relay.abandon(nonce)
    }
}
