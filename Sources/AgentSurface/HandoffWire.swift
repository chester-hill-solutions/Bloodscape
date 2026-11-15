import BaseKit
import EngineBridge
import Foundation

/// Wire framing for the local, ID-only handoff nudge. State remains retrievable through get_cooperation.
enum HandoffWire {
    static func notification(_ handoff: AgentHandoff) -> String {
        let object: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "notifications/crab/handoff",
            "params": [
                "handoff_id": handoff.id,
                "tab_id": handoff.tabID.rawValue,
                "kind": handoff.kind.rawValue,
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}
