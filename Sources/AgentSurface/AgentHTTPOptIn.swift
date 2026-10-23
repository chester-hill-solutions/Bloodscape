import Foundation

/// Whether a client may reach the tier-2 listener, and with what credential.
///
/// Resolved the same way `EngineConfiguration.RemoteDebugging.optedIn` resolves CDP, and the
/// parallel is deliberate: both turn on a port that every local process can reach, so both must
/// answer the same two questions the same way — *was this asked for* (default no), and *what happens
/// on a typo* (nothing; an unrecognised value leaves it off).
///
/// The token override exists because verification has to be able to authenticate. It is **not** the
/// product path: a token supplied by the environment is a token that is visible to anything which
/// can read the process environment, which is a worse credential than one that only ever lives in
/// memory. Production mints one and shows it once (`AgentSurfaceHost.mintedToken`).
public enum AgentHTTPOptIn {

    /// Default: **off.** An unrecognised value is also off, because a typo must never be the thing
    /// that exposes a session.
    public static func enabled(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        settingsEnabled: Bool = false,
        variable: String = "CRAB_AGENT_HTTP"
    ) -> Bool {
        guard let raw = environment[variable]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            !raw.isEmpty
        else {
            return settingsEnabled
        }
        switch raw {
        case "0", "off", "no", "false": return false
        case "1", "on", "yes", "true", "ephemeral": return true
        default: return false
        }
    }

    /// A token to use instead of minting one. Empty or absent means "mint".
    ///
    /// Shape-checked rather than trusted: a token this server would refuse to compare against — an
    /// empty one, or one with whitespace that could never survive a header round-trip — is treated as
    /// "no override", so it fails loudly at the point of use rather than silently making every
    /// request unauthenticatable.
    public static func tokenOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        variable: String = "CRAB_AGENT_HTTP_TOKEN"
    ) -> String? {
        guard let raw = environment[variable]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.allSatisfy({ $0.isASCII && !$0.isWhitespace })
        else {
            return nil
        }
        return raw
    }
}
