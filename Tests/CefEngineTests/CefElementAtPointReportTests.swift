import EngineBridge
import Foundation
import Testing

@testable import CefEngine

@Suite("Point report framing and owner isolation")
struct CefElementAtPointReportTests {
    private func frame(_ json: String, nonce: String = "point-1") -> String {
        "\(EngineElementAtPointReport.sentinel)\(nonce):\(json)"
    }

    private var found: String {
        #"{"found":true,"handle":"eh_doc_1","role":"passage","text":"Text: 🦀","box":{"x":1,"y":2,"width":30,"height":40},"isEditable":false}"#
    }

    @Test("a passage and an answered absence remain distinct from malformed or unrelated frames")
    func frames() throws {
        let report = try #require(EngineElementAtPointReport.parse(frame(found)))
        #expect(report.nonce == "point-1")
        #expect(report.element?.role == "passage")
        #expect(report.element?.text == "Text: 🦀")
        let absent = try #require(EngineElementAtPointReport.parse(frame(#"{"found":false}"#)))
        #expect(absent.element == nil)
        #expect(EngineElementAtPointReport.parse(frame(found, nonce: "")) == nil)
        #expect(EngineElementAtPointReport.parse("ordinary console text") == nil)
        #expect(EngineElementBoxReport.parse(frame(found)) == nil)
        #expect(EngineElementAtPointReport.parse("\(EngineElementBoxReport.sentinel)n:\(found)") == nil)
    }

    @Test("malformed targets, invented roles and invalid geometry are rejected")
    func malformedTargets() {
        for json in ["{}", #"{"found":"true"}"#, #"{"found":true}"#,
                     found.replacingOccurrences(of: "eh_doc_1", with: "selector(#button)"),
                     found.replacingOccurrences(of: "passage", with: "admin"),
                     found.replacingOccurrences(of: "\"width\":30", with: "\"width\":0"),
                     found.replacingOccurrences(of: "\"height\":40", with: "\"height\":1e999") ] {
            #expect(EngineElementAtPointReport.parse(frame(json)) == nil)
        }
        #expect(EngineElementAtPointReport.parse(frame(String(repeating: " ", count: 32_769))) == nil)
    }

    @Test("a foreign tab cannot deliver another tab's point report, including an early response")
    func ownerIsolationAndEarlyDelivery() async throws {
        let relay = CefElementAtPointRelay()
        let owner = EngineTabID.mint(), stranger = EngineTabID.mint()
        let report = try #require(EngineElementAtPointReport.parse(frame(found)))
        relay.expect(report.nonce, from: owner)
        #expect(!relay.deliver(report, from: stranger))
        #expect(relay.deliver(report, from: owner))
        #expect(await relay.wait(for: report.nonce, timeout: .seconds(1)) == report)
        #expect(!relay.deliver(report, from: owner))
    }

    @Test("timed-out and abandoned point reports cannot revive completed reads")
    func completedReadsDropLateReports() async throws {
        let relay = CefElementAtPointRelay(), owner = EngineTabID.mint()
        let report = try #require(EngineElementAtPointReport.parse(frame(found)))
        relay.expect(report.nonce, from: owner)
        #expect(await relay.wait(for: report.nonce, timeout: .milliseconds(1)) == nil)
        #expect(!relay.deliver(report, from: owner))
        relay.expect(report.nonce, from: owner)
        relay.abandon(report.nonce)
        #expect(!relay.deliver(report, from: owner))
    }
}
