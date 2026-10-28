import Foundation

public enum AgentMCPConfigurationError: Error, Equatable, CustomStringConvertible {
    case missingBridge, invalidSupportDirectory, encodingFailed
    public var description: String {
        switch self {
        case .missingBridge: "The bundled crab-mcp executable is missing or cannot run. Rebuild or reinstall the app before copying its MCP configuration."
        case .invalidSupportDirectory: "The browser support directory must be an absolute local directory."
        case .encodingFailed: "The browser's MCP configuration could not be encoded."
        }
    }
}

/// Generates configuration for the existing bundled bridge. No PATH lookup or credentials are used.
public struct AgentMCPConfiguration: Sendable, Equatable {
    public let commandURL: URL
    public let supportDirectory: URL
    public let json: String

    /// The injected check must establish that the candidate is an existing executable file.
    public static func resolve(executableURL: URL?, supportDirectory: URL,
        isExecutable: (URL) -> Bool = { candidate in
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: candidate.path, isDirectory: &directory)
                && !directory.boolValue && FileManager.default.isExecutableFile(atPath: candidate.path)
        }) throws -> Self {
        guard let executableURL, executableURL.isFileURL, executableURL.path.hasPrefix("/") else {
            throw AgentMCPConfigurationError.missingBridge
        }
        guard supportDirectory.isFileURL, supportDirectory.path.hasPrefix("/") else {
            throw AgentMCPConfigurationError.invalidSupportDirectory
        }
        let bridge = executableURL.deletingLastPathComponent().appendingPathComponent("crab-mcp").standardizedFileURL
        guard isExecutable(bridge) else { throw AgentMCPConfigurationError.missingBridge }
        let json = try Self.json(command: bridge.path, support: supportDirectory.path, includeType: false)
        return Self(commandURL: bridge, supportDirectory: supportDirectory, json: json)
    }

    public func setup(for client: AgentSetupClient) throws -> String {
        if client == .codex {
            return "[mcp_servers.crab-browser]\ncommand = \(Self.tomlString(commandURL.path))\n\n[mcp_servers.crab-browser.env]\nCRAB_SUPPORT_DIR = \(Self.tomlString(supportDirectory.path))\n"
        }
        guard client == .cursor else { return json }
        return try Self.json(command: commandURL.path, support: supportDirectory.path, includeType: true)
    }

    private static func json(command: String, support: String, includeType: Bool) throws -> String {
        var entry: [String: Any] = ["command": command, "env": ["CRAB_SUPPORT_DIR": support]]
        if includeType { entry["type"] = "stdio" }
        let data = try JSONSerialization.data(withJSONObject: ["mcpServers": ["crab-browser": entry]],
                                             options: [.prettyPrinted, .sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else { throw AgentMCPConfigurationError.encodingFailed }
        return text
    }

    /// Copied for review only. Every path is a single shell argument, including quotes/newlines.
    public var codexRegistrationCommand: String {
        "codex mcp add crab-browser --env \(Self.shellQuote("CRAB_SUPPORT_DIR=" + supportDirectory.path)) -- \(Self.shellQuote(commandURL.path))"
    }

    /// Opens Cursor's own confirmation only when the person follows the link. No page data is included.
    public func cursorInstallURL() throws -> URL {
        let object = try JSONSerialization.jsonObject(with: Data(setup(for: .cursor).utf8)) as? [String: Any]
        guard let servers = object?["mcpServers"] as? [String: Any] else { throw AgentMCPConfigurationError.encodingFailed }
        let payload = try JSONSerialization.data(withJSONObject: servers, options: [.sortedKeys]).base64EncodedString()
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encoded = payload.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            throw AgentMCPConfigurationError.encodingFailed
        }
        var components = URLComponents()
        components.scheme = "cursor"
        components.host = "anysphere.cursor-deeplink"
        components.path = "/mcp/install"
        components.percentEncodedQuery = "name=crab-browser&config=" + encoded
        guard let url = components.url else { throw AgentMCPConfigurationError.encodingFailed }
        return url
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private static func tomlString(_ value: String) -> String {
        var result = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: result += "\\\""
            case 0x5c: result += "\\\\"
            case 0...0x1f, 0x7f: result += String(format: "\\u%04X", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }
}
