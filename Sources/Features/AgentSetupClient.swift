import Foundation

/// The person's choice of instructions, not a claim about the identity of a connected session.
public enum AgentSetupClient: String, CaseIterable, Sendable {
    case codex, claudeDesktop, cursor, other

    public var name: String {
        switch self {
        case .codex: "Codex"
        case .claudeDesktop: "Claude Desktop"
        case .cursor: "Cursor"
        case .other: "Another MCP app"
        }
    }

    public var configurationLocation: String {
        switch self {
        case .codex: "~/.codex/config.toml (or your custom Codex configuration directory)"
        case .claudeDesktop: "~/Library/Application Support/Claude/claude_desktop_config.json"
        case .cursor: "~/.cursor/mcp.json"
        case .other: "Your app's local MCP server settings"
        }
    }

    public var instructions: String {
        switch self {
        case .codex:
            "Add the copied server block to your Codex configuration. Keep your other settings; replace only an existing crab-browser entry. Restart the server in your client's MCP settings, then start a new chat."
        case .claudeDesktop:
            "Open Claude Desktop → Settings → Developer → Edit Config. Add crab-browser under mcpServers, keeping other entries. Save, fully quit Claude Desktop, then reopen it."
        case .cursor:
            "Use Add to Cursor to review the connection there, or add crab-browser under mcpServers in your personal mcp.json, keeping other servers. Save and restart Cursor, then start an Agent chat."
        case .other:
            "Add a local STDIO server using the command and environment shown in the copied JSON. Your app may use different configuration keys; check its setup guide."
        }
    }

    public var restartInstruction: String {
        switch self {
        case .codex: "Restart crab-browser in your client's MCP settings and start a new chat. Check that the server is enabled."
        case .claudeDesktop: "Fully quit Claude Desktop, reopen it, then check Settings → Developer for crab-browser errors."
        case .cursor: "Restart Cursor, then check its MCP settings and MCP Logs for crab-browser errors."
        case .other: "Restart or reconnect this local server in your agent app and check its connection log."
        }
    }

    public var guideURL: URL {
        switch self {
        case .codex: URL(string: "https://learn.chatgpt.com/docs/extend/mcp?surface=cli")!
        case .claudeDesktop, .other: URL(string: "https://modelcontextprotocol.io/docs/develop/connect-local-servers")!
        case .cursor: URL(string: "https://cursor.com/docs/mcp")!
        }
    }

    public var copyLabel: String { "Copy \(name == "Another MCP app" ? "MCP" : name) setup" }

    public func recovery(for phase: AgentSetupStatus.Phase, hasConnectedAgents: Bool,
                         hasExistingConversation: Bool = false) -> String {
        switch phase {
        case .connect:
            hasConnectedAgents ? "A connection is available. Choose your agent in Connected agent above; the app choice here only changes setup instructions."
                : restartInstruction + " Keep CrabScape open; its connection will appear above."
        case .disconnected:
            restartInstruction + " Choose its new connection above. Your saved draft stays with its original recipient until you explicitly change it in Conversation."
        case .firstReply:
            (hasExistingConversation ? "Continue your conversation below, review its captured excerpt and consent, then send. "
                : "Prepare a page summary below, review the excerpt and consent in Conversation, then send. ")
                + "The request is delivered over this connection; if it stays unanswered, your agent may still be working."
        case .verified:
            "Open Conversation to read the reply. Reply delivery does not verify the answer's accuracy."
        }
    }
}

public enum AgentStarterQuestion: Sendable {
    case custom, summary
    public var text: String {
        switch self {
        case .custom: ""
        case .summary: "Summarize this page's key points and the next useful step, if the excerpt supports one. Use only the provided excerpt and say what is missing. Do not click or submit anything."
        }
    }
}
