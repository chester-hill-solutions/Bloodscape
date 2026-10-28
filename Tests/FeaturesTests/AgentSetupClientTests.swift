import Foundation
import Testing
@testable import Features

@Suite("Client-specific setup formats and recovery")
struct AgentSetupClientTests {
    private func config() throws -> AgentMCPConfiguration {
        try .resolve(executableURL: URL(fileURLWithPath: "/Applications/Crab 'quoted' \"测试\" 🦀.app/Contents/MacOS/CrabApp"),
            supportDirectory: URL(fileURLWithPath: "/private/tmp/Support '$(echo unsafe)' `echo nope`\n🦀"), isExecutable: { _ in true })
    }

    @Test("Codex receives TOML with escaped local paths and its own configuration table")
    func codexTOML() throws {
        let c = try config(), text = try c.setup(for: .codex)
        #expect(text.hasPrefix("[mcp_servers.crab-browser]\n"))
        #expect(text.contains("[mcp_servers.crab-browser.env]") && text.contains("CRAB_SUPPORT_DIR = "))
        #expect(text.contains("\\\"测试\\\"") && text.contains("\\u000A"))
        #expect(!text.contains("mcpServers") && !text.contains("\\/"))
        #expect(text.contains("🦀") && !text.contains("API_KEY"))
    }

    @Test("Claude and generic JSON preserve the existing two-field local bridge contract")
    func claudeJSON() throws {
        let c = try config()
        for client in [AgentSetupClient.claudeDesktop, .other] {
            let object = try #require(JSONSerialization.jsonObject(with: Data(c.setup(for: client).utf8)) as? [String: Any])
            let servers = try #require(object["mcpServers"] as? [String: Any])
            let server = try #require(servers["crab-browser"] as? [String: Any])
            #expect(server["command"] as? String == c.commandURL.path)
            #expect(server["env"] as? [String: String] == ["CRAB_SUPPORT_DIR": c.supportDirectory.path])
            #expect(Set(server.keys) == ["command", "env"])
        }
    }

    @Test("Cursor receives an explicit stdio type without altering command or environment")
    func cursorJSON() throws {
        let c = try config()
        let object = try #require(JSONSerialization.jsonObject(with: Data(c.setup(for: .cursor).utf8)) as? [String: Any])
        let servers = try #require(object["mcpServers"] as? [String: Any])
        let server = try #require(servers["crab-browser"] as? [String: Any])
        #expect(server["type"] as? String == "stdio")
        #expect(server["command"] as? String == c.commandURL.path)
        #expect(server["env"] as? [String: String] == ["CRAB_SUPPORT_DIR": c.supportDirectory.path])
    }

    @Test("registration commands quote complete arguments even with shell metacharacters")
    func shellArgumentsRemainQuoted() throws {
        let command = try config().codexRegistrationCommand
        #expect(command.hasPrefix("codex mcp add crab-browser --env 'CRAB_SUPPORT_DIR="))
        #expect(command.contains("'\"'\"'") && command.contains(" -- '/Applications/"))
        #expect(!command.contains("&&") && !command.contains("--dangerously"))
    }

    @Test("Cursor install links round trip only the local server configuration with safe query encoding")
    func cursorInstallLink() throws {
        let c = try config(), url = try c.cursorInstallURL()
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "cursor" && components.host == "anysphere.cursor-deeplink")
        #expect(components.path == "/mcp/install" && !url.absoluteString.contains("+"))
        #expect(components.queryItems?.first(where: { $0.name == "name" })?.value == "crab-browser")
        let encoded = try #require(components.queryItems?.first(where: { $0.name == "config" })?.value)
        let data = try #require(Data(base64Encoded: encoded))
        let servers = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let server = try #require(servers["crab-browser"] as? [String: Any])
        #expect(Set(servers.keys) == ["crab-browser"])
        #expect(server["command"] as? String == c.commandURL.path && server["type"] as? String == "stdio")
        #expect(server["env"] as? [String: String] == ["CRAB_SUPPORT_DIR": c.supportDirectory.path])
        #expect(Set(server.keys) == ["command", "type", "env"])
    }

    @Test("recovery distinguishes a selectable connection, a reply wait and disconnected delivery")
    func recoveryFollowsObservedStage() {
        #expect(AgentSetupClient.codex.recovery(for: .connect, hasConnectedAgents: true).contains("Choose your agent"))
        #expect(AgentSetupClient.claudeDesktop.recovery(for: .connect, hasConnectedAgents: false).contains("Fully quit Claude Desktop"))
        #expect(AgentSetupClient.cursor.recovery(for: .firstReply, hasConnectedAgents: true)
            .contains("delivered over this connection"))
        #expect(AgentSetupClient.codex.recovery(for: .disconnected, hasConnectedAgents: true).contains("original recipient"))
        #expect(AgentSetupClient.codex.recovery(for: .verified, hasConnectedAgents: true).contains("does not verify"))
        let existing = AgentSetupClient.codex.recovery(for: .firstReply, hasConnectedAgents: true, hasExistingConversation: true)
        #expect(existing.contains("Continue your conversation") && !existing.contains("Prepare a page summary"))
        #expect(!AgentSetupClient.codex.recovery(for: .firstReply, hasConnectedAgents: true).contains("pickup"))
        #expect(Set(AgentSetupClient.allCases.map(\.guideURL.scheme)) == ["https"])
    }
}
