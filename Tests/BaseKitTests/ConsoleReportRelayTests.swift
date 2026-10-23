import EngineBridge
import Foundation
import Testing

/// The console-channel matching table, and the one rule SR-4 is about: a report belongs to a read only
/// when it carries **both** that read's nonce and the tab the read was issued for.
///
/// In `BaseKitTests` for the same reason ``EnginePageTextReportTests`` is: this is CEF-free machinery that
/// lives in the seam precisely so it *can* be tested here. The review left SR-4 open because the matching
/// was inside `CefEngine`, which has no test target and cannot get one without linking CEF — so the fix
/// was to move the matching above the CEF boundary, and these are the tests that make it count.
///
/// The failure mode being guarded is the one SR-1 named: a rule that passes its own tests while protecting
/// nothing, because the *wiring* is what is wrong. That is also why the wrong-owner case below asserts
/// that the real answer still arrives — a check that merely dropped the read would pass a weaker test and
/// break every read.
@Suite("Console report relay — a report must come from the tab the read was issued for")
struct ConsoleReportRelayTests {

    @Test("a report from the owning tab is delivered to the waiting read")
    func ownerIsDelivered() async {
        let relay = ConsoleReportRelay<String, String>()
        let owner = EngineTabID.mint()
        relay.expect("n1", from: owner) { $0 }

        #expect(relay.deliver(nonce: "n1", from: owner, value: "hello"))
        #expect(await relay.wait(for: "n1", timeout: .milliseconds(200)) == "hello")
    }

    /// **The SR-4 regression.** The same nonce, reported by a different tab, must not answer this read —
    /// and must not consume it either, so the real report still lands afterwards.
    @Test("a report with the right nonce but the wrong tab is dropped, and the read survives")
    func wrongOwnerIsDroppedAndTheReadSurvives() async {
        let relay = ConsoleReportRelay<String, String>()
        let owner = EngineTabID.mint()
        let other = EngineTabID.mint()
        relay.expect("n1", from: owner) { $0 }

        #expect(relay.deliver(nonce: "n1", from: other, value: "forged") == false,
                "a page cannot answer another tab's read just by guessing the nonce")

        // The pending read must be untouched: the tab it was issued to can still answer it.
        #expect(relay.deliver(nonce: "n1", from: owner, value: "real"))
        #expect(await relay.wait(for: "n1", timeout: .milliseconds(200)) == "real")
    }

    @Test("a report for a nonce we never issued is dropped")
    func unknownNonceIsDropped() {
        let relay = ConsoleReportRelay<String, String>()
        #expect(relay.deliver(nonce: "never-issued", from: EngineTabID.mint(), value: "x") == false)
    }

    /// The transform runs **at delivery**, not at `wait`, so the stored answer is already what the caller
    /// asked for — this is how the page-text read keeps its byte cap while sharing this table.
    @Test("the transform runs at delivery, so the stored answer is bounded")
    func transformRunsAtDelivery() async {
        let relay = ConsoleReportRelay<String, Int>()
        let owner = EngineTabID.mint()
        relay.expect("n1", from: owner) { $0.count }

        #expect(relay.deliver(nonce: "n1", from: owner, value: "abcd"))
        #expect(await relay.wait(for: "n1", timeout: .milliseconds(200)) == 4)
    }

    @Test("a page that never reports is a timeout, not a hang")
    func unansweredIsATimeout() async {
        let relay = ConsoleReportRelay<String, String>()
        relay.expect("n1", from: EngineTabID.mint()) { $0 }
        #expect(await relay.wait(for: "n1", timeout: .milliseconds(60)) == nil)
    }

    @Test("abandon releases a waiter with nil, and a late report finds nothing")
    func abandonReleasesAndLateReportsFindNothing() async {
        let relay = ConsoleReportRelay<String, String>()
        let owner = EngineTabID.mint()
        relay.expect("n1", from: owner) { $0 }

        relay.abandon("n1")
        #expect(await relay.wait(for: "n1", timeout: .milliseconds(60)) == nil)
        #expect(relay.deliver(nonce: "n1", from: owner, value: "late") == false,
                "a report arriving after the timeout must not resume a read that is already done")
    }
}
