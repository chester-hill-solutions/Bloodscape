import Foundation

/// The `mcpServers` fragment a client pastes into its configuration.
///
/// It points at **`crab-mcp`**, not at `crab`: an MCP client spawns a stdio server, and `crab-mcp`
/// is that server. `crab` is the human-facing CLI and is not an MCP transport.
public enum MCPSnippet {

    /// A complete `mcp.json`-shaped object with one server entry.
    public static func json(command: String, serverName: String = "crab") -> String {
        let object: [String: Any] = [
            "mcpServers": [
                serverName: [
                    "command": command,
                    "args": [],
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else {
            return "{}"
        }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
