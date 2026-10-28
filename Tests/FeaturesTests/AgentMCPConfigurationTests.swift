import Foundation
import Testing

@testable import Features

@Suite("MCP setup configuration names only a checked bundled bridge")
struct AgentMCPConfigurationTests {
    @Test("missing bundle or missing executable never produces an optimistic PATH command")
    func missingBridgeFailsClosed() {
        let support = URL(fileURLWithPath: "/private/tmp/browser-support")
        #expect(throws: AgentMCPConfigurationError.missingBridge) {
            try AgentMCPConfiguration.resolve(executableURL: nil, supportDirectory: support)
        }
        var checked: [URL] = []
        #expect(throws: AgentMCPConfigurationError.missingBridge) {
            try AgentMCPConfiguration.resolve(executableURL: URL(fileURLWithPath: "/Applications/Browser.app/Contents/MacOS/CrabApp"),
                supportDirectory: support, isExecutable: { checked.append($0); return false })
        }
        #expect(checked.map(\.path) == ["/Applications/Browser.app/Contents/MacOS/crab-mcp"])
    }

    @Test("spaces, Unicode and quotes round trip through JSON without extra environment or credentials")
    func escapedPathsRoundTrip() throws {
        let executable = URL(fileURLWithPath: "/Applications/Crab \"测试\" 🦀.app/Contents/MacOS/CrabApp")
        let support = URL(fileURLWithPath: "/private/tmp/Browser support/\"quoted\" café")
        let configuration = try AgentMCPConfiguration.resolve(executableURL: executable, supportDirectory: support,
                                                               isExecutable: { _ in true })
        let object = try #require(JSONSerialization.jsonObject(with: Data(configuration.json.utf8)) as? [String: Any])
        let servers = try #require(object["mcpServers"] as? [String: Any])
        let bridge = try #require(servers["crab-browser"] as? [String: Any])
        #expect(bridge["command"] as? String == configuration.commandURL.path)
        #expect(configuration.commandURL.path == executable.deletingLastPathComponent().appendingPathComponent("crab-mcp").path)
        #expect(bridge["env"] as? [String: String] == ["CRAB_SUPPORT_DIR": support.path])
        #expect(Set(bridge.keys) == ["command", "env"])
        #expect(Set(servers.keys) == ["crab-browser"])
    }

    @Test("the default check requires an executable regular file and refuses directories")
    func realExecutableCheck() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("crab-mcp-config-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("CrabApp"), bridge = root.appendingPathComponent("crab-mcp")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: bridge)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bridge.path)
        #expect(throws: AgentMCPConfigurationError.missingBridge) {
            try AgentMCPConfiguration.resolve(executableURL: source, supportDirectory: root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bridge.path)
        #expect(try AgentMCPConfiguration.resolve(executableURL: source, supportDirectory: root).commandURL == bridge)
        try FileManager.default.removeItem(at: bridge)
        try FileManager.default.createDirectory(at: bridge, withIntermediateDirectories: false)
        #expect(throws: AgentMCPConfigurationError.missingBridge) {
            try AgentMCPConfiguration.resolve(executableURL: source, supportDirectory: root)
        }
    }

    @Test("nonlocal executable and support URLs are refused before configuration is produced")
    func nonlocalPathsAreInvalid() {
        #expect(throws: AgentMCPConfigurationError.missingBridge) {
            try AgentMCPConfiguration.resolve(executableURL: URL(string: "https://example.invalid/CrabApp"),
                supportDirectory: URL(fileURLWithPath: "/private/tmp"), isExecutable: { _ in true })
        }
        #expect(throws: AgentMCPConfigurationError.invalidSupportDirectory) {
            try AgentMCPConfiguration.resolve(executableURL: URL(fileURLWithPath: "/Applications/Browser/CrabApp"),
                supportDirectory: URL(string: "https://example.invalid/support")!, isExecutable: { _ in true })
        }
    }
}
