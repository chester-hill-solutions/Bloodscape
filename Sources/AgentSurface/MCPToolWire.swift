import Foundation

/// One encoding path for tool replies, including their text wrappers and the caller's request ID.
enum MCPToolWire {
    static let maximumMessageBytes = 4 * 1024 * 1024 - 16 * 1024
    @TaskLocal static var requestID: MCPID?

    static func result(text: String, isError: Bool = false, id: MCPID?) -> MCPResponse {
        var result: [String: MCPValue] = ["content": .array([
            .object(["type": .string("text"), "text": .string(text)])
        ])]
        if isError { result["isError"] = .bool(true) }
        return .result(.object(result), id: id)
    }

    static func text(_ result: ToolResult) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(result), as: UTF8.self)
    }

    static func byteCount(_ result: ToolResult, id: MCPID? = requestID) throws -> Int {
        try self.result(text: text(result), id: id).jsonLine.utf8.count + 1
    }

    static func boundedLine(text: String, isError: Bool, id: MCPID?) -> String {
        let line = result(text: text, isError: isError, id: id).jsonLine
        guard line.utf8.count + 1 > maximumMessageBytes else { return line }
        let message = "Tool response exceeds the wire limit. Request a smaller page or read budget."
        let refusal = result(text: message, isError: true, id: id).jsonLine
        if refusal.utf8.count + 1 <= maximumMessageBytes { return refusal }
        // An oversized request ID must not make even the refusal exceed the transport limit.
        return MCPResponse.failure(MCPError(.invalidParams, "Request ID exceeds the response wire budget."), id: nil).jsonLine
    }
}
