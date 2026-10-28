import Foundation

/// Where a Jev call goes and what authenticates it.
///
/// Two carriers matter today, and they differ in all three fields — endpoint, key, model — which is
/// exactly why this is one value instead of three parameters a caller can mix up:
///
/// | Carrier | Endpoint | Model |
/// |---|---|---|
/// | OpenCode's gateway | `opencode.ai/inference/systemone/v1/systemone` | `jev-1.13` |
/// | OpenRouter Decisions | `openrouter.ai/api/alpha/decisions` | `~typesafe/jev-latest` |
/// | TypeSafe direct | `api.typesafe.ai/v1/systemone` | `jev-latest` |
///
/// OpenRouter is not a chat-completions shim: its Decisions API takes the **same** `{model, state,
/// questions}` body and returns the same typed answers, so nothing here parses prose.
///
/// **OpenCode is preferred**, because it is the credential this machine already has: the app runs
/// inside OpenCode, so its key is the one a person is most likely to have. TypeSafe remains the
/// fallback for anyone with their own account. A key that has expired is still *found* here — the
/// transport is where a 401 becomes visible, and silently skipping a configured carrier would make
/// "it stopped working" indistinguishable from "it was never set up".
public struct JevCredentials: Sendable, Equatable {
    public enum Carrier: String, Sendable, Equatable {
        case openCode
        case openRouter
        case typeSafe
    }

    public var carrier: Carrier
    public var apiKey: String
    public var endpoint: URL
    public var model: String

    public init(carrier: Carrier, apiKey: String, endpoint: URL, model: String) {
        self.carrier = carrier
        self.apiKey = apiKey
        self.endpoint = endpoint
        self.model = model
    }

    /// OpenCode's own gateway. The model id is the gateway's, not TypeSafe's alias.
    public static let openCodeEndpoint = URL(string: "https://opencode.ai/inference/systemone/v1/systemone")!
    public static let openCodeModel = "jev-1.13"
    public static let openRouterEndpoint = URL(string: "https://openrouter.ai/api/alpha/decisions")!
    /// OpenRouter's moving alias. Pinning a version (`typesafe/jev-1.14`) is possible, but the alias is
    /// what its own client maps `jev-latest` to, and it reports the effective snapshot in the answer.
    public static let openRouterModel = "~typesafe/jev-latest"
    public static let typeSafeEndpoint = URL(string: "https://api.typesafe.ai/v1/systemone")!
    public static let typeSafeModel = "jev-latest"

    /// Where OpenCode keeps credentials. Injectable so the resolution rules can be tested without
    /// reading (or writing) the real file.
    public static var defaultAuthURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/opencode/auth.json")
    }

    /// Resolves the carrier in preference order: explicit environment keys first, then OpenCode's
    /// stored credentials.
    ///
    /// **Environment before file, deliberately.** `auth.json` is ambient: it belongs to the person's
    /// other tools and can hold a key that has since been rotated or revoked. A stale entry there must
    /// not shadow a working key the person just exported — that failure looks exactly like "Jev is
    /// broken", which is the one thing this resolution must not do. Exporting a key is a per-run
    /// choice, so it wins; the stored key is the convenience fallback.
    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        openCodeAuthURL: URL = JevCredentials.defaultAuthURL
    ) -> JevCredentials? {
        if let key = nonEmpty(environment["OPENCODE_API_KEY"]) {
            return JevCredentials(
                carrier: .openCode, apiKey: key,
                endpoint: openCodeEndpoint, model: openCodeModel
            )
        }
        if let key = nonEmpty(environment["OPENROUTER_API_KEY"]) {
            return JevCredentials(
                carrier: .openRouter, apiKey: key,
                endpoint: openRouterEndpoint, model: openRouterModel
            )
        }
        if let key = nonEmpty(environment["TYPESAFE_API_KEY"]) {
            return JevCredentials(
                carrier: .typeSafe, apiKey: key,
                endpoint: typeSafeEndpoint, model: typeSafeModel
            )
        }
        if let key = storedOpenCodeKey(at: openCodeAuthURL) {
            return JevCredentials(
                carrier: .openCode, apiKey: key,
                endpoint: openCodeEndpoint, model: openCodeModel
            )
        }
        return nil
    }

    /// Reads `~/.local/share/opencode/auth.json`, which stores one entry per provider as
    /// `{"type": "...", "key": "..."}`. `opencode-go` is the second account slot, tried after the
    /// first — the same order OpenCode itself documents.
    static func storedOpenCodeKey(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        for provider in ["opencode", "opencode-go"] {
            guard let entry = object[provider] as? [String: Any],
                  let key = nonEmpty(entry["key"] as? String)
            else { continue }
            return key
        }
        return nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }

    /// What to tell the person when nothing is configured. Names the two paths rather than one, so a
    /// TypeSafe user is not told to create an OpenCode key they do not need.
    public static let missingKeyMessage =
        "Add a Jev key: OPENCODE_API_KEY, OpenCode's stored credentials, OPENROUTER_API_KEY, or TYPESAFE_API_KEY."
}
