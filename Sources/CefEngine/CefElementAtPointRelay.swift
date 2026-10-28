import EngineBridge
import Foundation

/// Point reports use the same expect-before-inject, owner-scoped console relay as box reads.
final class CefElementAtPointRelay: @unchecked Sendable {
    static let shared = CefElementAtPointRelay()
    private let relay = ConsoleReportRelay<EngineElementAtPointReport, EngineElementAtPointReport>()

    func expect(_ nonce: String, from owner: EngineTabID) {
        relay.expect(nonce, from: owner) { $0 }
    }

    func wait(for nonce: String, timeout: Duration) async -> EngineElementAtPointReport? {
        await relay.wait(for: nonce, timeout: timeout)
    }

    @discardableResult
    func deliver(_ report: EngineElementAtPointReport, from owner: EngineTabID) -> Bool {
        relay.deliver(nonce: report.nonce, from: owner, value: report)
    }

    func abandon(_ nonce: String) { relay.abandon(nonce) }
}
