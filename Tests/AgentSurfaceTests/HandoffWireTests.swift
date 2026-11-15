import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

@Suite("Agent handoff notice wire")
struct HandoffWireTests {
    @Test("handoff notice contains only stable IDs and the transition kind")
    func idOnlyHandoff() throws {
        let handoff = AgentHandoff(id: "ho_test", targetSessionID: "as_private",
            tabID: SidebarItemID(rawValue: "si_test"), kind: .resumed,
            occurredAt: Date(timeIntervalSince1970: 123))

        let object = try #require(try JSONSerialization.jsonObject(
            with: Data(HandoffWire.notification(handoff).utf8)) as? [String: Any]
        )
        #expect(object["jsonrpc"] as? String == "2.0")
        #expect(object["method"] as? String == "notifications/crab/handoff")
        #expect(object["id"] == nil)
        let params = try #require(object["params"] as? [String: String])
        #expect(params == ["handoff_id": "ho_test", "tab_id": "si_test", "kind": "resumed"])
        #expect(!HandoffWire.notification(handoff).contains("as_private"))
        #expect(!HandoffWire.notification(handoff).contains("private"))
    }
}
