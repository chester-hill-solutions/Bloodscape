import Foundation

/// One encoding path for tool replies, including their text wrappers and the caller's request ID.
enum MCPToolWire {
    static let maximumMessageBytes = 4 * 1024 * 1024 - 16 * 1024
    @TaskLocal static var requestID: MCPID?

    /// The one `outputSchema` every tool publishes: the uniform `ToolResult` envelope.
    ///
    /// `data` is a JSON-encoded string, deliberately: a per-tool payload schema would be a second
    /// contract to maintain for every read, and the envelope is the part a host actually needs to
    /// type. `additionalProperties` stays true so `outcome`/`change` and any later envelope field do
    /// not invalidate a result the schema was never asked to describe.
    static let resultOutputSchema = """
    {"type":"object","properties":{"tool":{"type":"string"},"provenance":{"type":"string"},"data":{"type":"string"},"note":{"type":"string"},"call_id":{"type":"string"}},"required":["tool","provenance","data"],"additionalProperties":true}
    """

    /// One encoding path for a tool reply, including its text wrapper, the caller's request ID and
    /// — for a failure — the machine-readable classification.
    ///
    /// `structuredContent` is present only when a failure is: a success carries no code, and a
    /// failure's prose stays in `content[0].text` unchanged. The classification itself is never
    /// derived here; `AgentSurfaceHost.toolFailure(for:)` decides it once, and this is only the
    /// encoding of what it decided.
    static func result(
        text: String, isError: Bool = false, failure: ToolFailure? = nil,
        structuredSuccess: Bool = false, id: MCPID?
    ) -> MCPResponse {
        var result: [String: MCPValue] = ["content": .array([
            .object(["type": .string("text"), "text": .string(text)])
        ])]
        if isError { result["isError"] = .bool(true) }
        if let failure {
            result["structuredContent"] = structuredContent(failure)
        } else if structuredSuccess, let envelope = MCPValue(jsonText: text),
                  case .object = envelope {
            // A success under a revision that advertises `outputSchema` owes the host the matching
            // `structuredContent`. It is the same object the text carries, not a second rendering.
            result["structuredContent"] = envelope
        }
        return .result(.object(result), id: id)
    }

    /// A failure's classification in the wire's own key spelling — `snake_case`, like `width_mode`
    /// and `call_id` beside it (DEC-20). The optional members are omitted rather than nulled, so a
    /// client never has to tell "absent" from "empty": `target` only when the failure names a thing
    /// to act on, `missing_capability` only for a policy denial, `loss` only when the call
    /// invalidated something the caller held.
    ///
    /// `loss.boundary` is a number in `loss.unit` — bytes for the reply backstop — and is paired
    /// with `unit` so a partial loss is never a bare integer a caller has to guess the meaning of.
    private static func structuredContent(_ failure: ToolFailure) -> MCPValue {
        var object: [String: MCPValue] = [
            "code": .string(failure.code),
            "retryable": .bool(failure.retryable),
            "hint": .string(failure.hint),
        ]
        if let target = failure.target { object["target"] = .string(target) }
        if let missing = failure.missingCapability { object["missing_capability"] = .string(missing) }
        if let loss = failure.loss {
            var lost: [String: MCPValue] = [
                "resource": .string(loss.resource),
                "extent": .string(loss.extent.rawValue),
            ]
            if let boundary = loss.boundary { lost["boundary"] = .number(Double(boundary)) }
            if let unit = loss.unit { lost["unit"] = .string(unit) }
            object["loss"] = .object(lost)
        }
        return .object(object)
    }

    static func text(_ result: ToolResult) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(result), as: UTF8.self)
    }

    static func byteCount(_ result: ToolResult, id: MCPID? = requestID) throws -> Int {
        try self.result(text: text(result), id: id).jsonLine.utf8.count + 1
    }

    static func boundedLine(
        text: String, isError: Bool, failure: ToolFailure? = nil,
        structuredSuccess: Bool = false, id: MCPID?
    ) -> String {
        let line = result(
            text: text, isError: isError, failure: failure,
            structuredSuccess: structuredSuccess, id: id
        ).jsonLine
        guard line.utf8.count + 1 > maximumMessageBytes else { return line }
        let message = "Tool response exceeds the wire limit. Request a smaller page or read budget."
        // The backstop's refusal is itself a classified failure: the call was fine, the reply was
        // too big, and a narrower ask on the same session can succeed — which is what the code and
        // the hint now say.
        let refusal = result(text: message, isError: true, failure: .replyTooLarge, id: id).jsonLine
        if refusal.utf8.count + 1 <= maximumMessageBytes { return refusal }
        // An oversized request ID must not make even the refusal exceed the transport limit.
        return MCPResponse.failure(MCPError(.invalidParams, "Request ID exceeds the response wire budget."), id: nil).jsonLine
    }
}
