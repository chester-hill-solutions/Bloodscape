import Foundation

/// The browser's user-visible preferences.
///
/// This is *product* state, not engine state: it is what the person expects to still be true
/// after a relaunch, and the engine has no opinion about any of it. Keeping it here means the
/// settings overlay, the omnibox, the navigation policy and (later) the agent surface all read
/// one value rather than each keeping a private copy that drifts.
///
/// The shape is deliberately a value type with no behaviour beyond host bookkeeping, because the
/// controller persists it wholesale on every change — a model that hides state behind methods
/// would make "what did we write to disk?" harder to answer than it needs to be.
public struct BrowserSettings: Codable, Sendable, Equatable {

    /// The engines the omnibox can search with.
    ///
    /// A fixed set rather than a free-form template URL: an engine is a *choice a person makes*,
    /// and a typo in a hand-entered template is indistinguishable from a broken address bar.
    public enum SearchEngine: String, Codable, Sendable, CaseIterable, Identifiable {
        case duckDuckGo
        case google
        case bing
        case brave
        case startpage

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .duckDuckGo: "DuckDuckGo"
            case .google: "Google"
            case .bing: "Bing"
            case .brave: "Brave Search"
            case .startpage: "Startpage"
            }
        }

        /// SF Symbol name, for the settings list.
        public var symbol: String {
            switch self {
            case .duckDuckGo: "magnifyingglass"
            case .google: "globe.americas.fill"
            case .bing: "binoculars.fill"
            case .brave: "shield.lefthalf.filled"
            case .startpage: "checkmark.shield.fill"
            }
        }

        /// Must contain `%s`. Omnibox replaces `%s` with the percent-encoded query.
        public var searchTemplate: String {
            switch self {
            case .duckDuckGo: "https://duckduckgo.com/?q=%s"
            case .google: "https://www.google.com/search?q=%s"
            case .bing: "https://www.bing.com/search?q=%s"
            case .brave: "https://search.brave.com/search?q=%s"
            case .startpage: "https://www.startpage.com/sp/search?query=%s"
            }
        }

        /// The public host, for display next to the engine name.
        public var host: String {
            switch self {
            case .duckDuckGo: "duckduckgo.com"
            case .google: "google.com"
            case .bing: "bing.com"
            case .brave: "search.brave.com"
            case .startpage: "startpage.com"
            }
        }
    }

    /// `nil` means "whatever the engine does by default" — not "blank page". The distinction
    /// matters because only the user's explicit choice should override engine behaviour.
    public var homepage: URL?
    public var newTabURL: URL?
    public var searchEngine: SearchEngine
    public var downloadsDirectory: URL?
    public var blocksAdsAndTrackers: Bool
    /// Hosts the navigation policy blocks *in addition to* the bundled filter list.
    public var additionalBlockedHosts: [String]
    /// Hosts that are never blocked, so a false positive is one click to undo rather than a
    /// setting the person has to fight the blocklist to keep.
    public var allowedHosts: [String]
    public var restoreSessionOnLaunch: Bool

    /// Whether the person has dismissed the first-run explanation.
    ///
    /// Not a feature switch: it records that the two-profile model and agent setup were shown once,
    /// so a blank launch does not repeat the card forever. Absent in older files, where `false` is
    /// the right answer — those people have not seen this surface either.
    public var hasSeenWelcome: Bool = false

    /// Whether profile storage (cookies, localStorage, sessions) survives a relaunch.
    ///
    /// **On by default**, because a browser that forgets every login on quit is not a browser a
    /// person can use daily. The engine reads this once at launch — CEF's profile storage is
    /// process-global — so changing it takes effect on the next launch, which the settings overlay
    /// says plainly.
    ///
    /// It is a separate switch from a private space: a private space always uses an in-memory
    /// profile, so its cookies are gone whatever this says. This setting is about the *ordinary*
    /// profile.
    public var persistSessionCookies: Bool = true

    /// Whether the user asked for the DevTools (CDP) endpoint. **Off by default.** CDP is
    /// unauthenticated and cannot be made otherwise, so it is an explicit choice rather than
    /// something that happens to be running — see `RemoteDebugging.optedIn` for the reasoning and the
    /// measured incident behind it.
    public var remoteDebuggingEnabled: Bool = false

    /// Whether the user asked for the **tier-2 agent HTTP** listener. Off by default for the same
    /// reason and with the same history: a bound port is reachable by every process on the machine.
    /// Unlike CDP this endpoint *is* authenticated — a bearer token, minted when it is switched on
    /// and shown once — so turning it on is a smaller decision than turning CDP on, but it is still
    /// a decision rather than a default.
    public var agentHTTPEnabled: Bool = false
    public var persistAgentSessions: Bool = false
    public var sitePermissions: [String: Bool] = [:]
    /// Whether the app may keep a local crash report after an abnormal exit. **Off by default**:
    /// a crash report is still diagnostic data about the person's machine, so it is opt-in. It is
    /// local-only; remote delivery is a separate decision (DEC-3).
    public var crashReportsEnabled: Bool = false

    public static let `default` = BrowserSettings()

    public init(
        homepage: URL? = nil,
        newTabURL: URL? = nil,
        searchEngine: SearchEngine = .duckDuckGo,
        downloadsDirectory: URL? = nil,
        blocksAdsAndTrackers: Bool = true,
        additionalBlockedHosts: [String] = [],
        allowedHosts: [String] = [],
        restoreSessionOnLaunch: Bool = true,
        persistSessionCookies: Bool = true,
        remoteDebuggingEnabled: Bool = false,
        agentHTTPEnabled: Bool = false,
        persistAgentSessions: Bool = false,
        sitePermissions: [String: Bool] = [:],
        crashReportsEnabled: Bool = false,
        hasSeenWelcome: Bool = false
    ) {
        self.homepage = homepage
        self.newTabURL = newTabURL
        self.searchEngine = searchEngine
        self.downloadsDirectory = downloadsDirectory
        self.blocksAdsAndTrackers = blocksAdsAndTrackers
        self.additionalBlockedHosts = additionalBlockedHosts
        self.allowedHosts = allowedHosts
        self.restoreSessionOnLaunch = restoreSessionOnLaunch
        self.persistSessionCookies = persistSessionCookies
        // Both of these were **inert parameters** until now: the properties carry `= false`
        // declaration defaults, so an initializer that took them and never assigned them meant
        // `BrowserSettings(remoteDebuggingEnabled: true)` built an object with it `false` — a
        // parameter that silently did nothing. Same class as the `togglePin` bug this codebase
        // already dug out once: a signature that promises something the body does not do.
        self.remoteDebuggingEnabled = remoteDebuggingEnabled
        self.agentHTTPEnabled = agentHTTPEnabled
        self.persistAgentSessions = persistAgentSessions
        self.sitePermissions = sitePermissions
        self.crashReportsEnabled = crashReportsEnabled
        self.hasSeenWelcome = hasSeenWelcome
    }

    // MARK: Decoding

    /// Decoded by hand, with a default for every key.
    ///
    /// The synthesized decoder would treat a key added in a *later* build as fatal on the older
    /// file it is missing from, which would silently reset every other setting to its default.
    /// A missing key is not corruption — it is an older file — so it must not take the rest of
    /// the document down with it.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        homepage = try container.decodeIfPresent(URL.self, forKey: .homepage)
        newTabURL = try container.decodeIfPresent(URL.self, forKey: .newTabURL)
        searchEngine = try container.decodeIfPresent(SearchEngine.self, forKey: .searchEngine) ?? .duckDuckGo
        downloadsDirectory = try container.decodeIfPresent(URL.self, forKey: .downloadsDirectory)
        blocksAdsAndTrackers = try container.decodeIfPresent(Bool.self, forKey: .blocksAdsAndTrackers) ?? true
        additionalBlockedHosts = try container.decodeIfPresent([String].self, forKey: .additionalBlockedHosts) ?? []
        allowedHosts = try container.decodeIfPresent([String].self, forKey: .allowedHosts) ?? []
        restoreSessionOnLaunch = try container.decodeIfPresent(Bool.self, forKey: .restoreSessionOnLaunch) ?? true
        // Defaults to **true** so a settings file written before this key existed starts persisting
        // sessions, which is the daily-driver behaviour; `false` is the explicit opt-out.
        persistSessionCookies = try container.decodeIfPresent(Bool.self, forKey: .persistSessionCookies) ?? true
        // Without this line the property would keep its declaration default on every load and the
        // user's "on" would silently revert to "off" on the next save.
        remoteDebuggingEnabled = try container.decodeIfPresent(Bool.self, forKey: .remoteDebuggingEnabled) ?? false
        agentHTTPEnabled = try container.decodeIfPresent(Bool.self, forKey: .agentHTTPEnabled) ?? false
        persistAgentSessions = try container.decodeIfPresent(Bool.self, forKey: .persistAgentSessions) ?? false
        sitePermissions = try container.decodeIfPresent([String: Bool].self, forKey: .sitePermissions) ?? [:]
        crashReportsEnabled = try container.decodeIfPresent(Bool.self, forKey: .crashReportsEnabled) ?? false
        hasSeenWelcome = try container.decodeIfPresent(Bool.self, forKey: .hasSeenWelcome) ?? false
    }

    // MARK: Host bookkeeping

    /// Trims, lowercases, strips scheme/`www.`/path/port/userinfo. Returns nil for input that
    /// is not a plausible host (empty, no dot and not `localhost`, contains whitespace).
    ///
    /// Returning `nil` rather than a best guess is the point: a host list is consulted on the
    /// navigation path, so a value that is *nearly* right is worse than an obvious refusal —
    /// `example` would never match anything, and a silently accepted fragment would look like
    /// the blocklist works while it does not.
    public static func normaliseHost(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Interior whitespace means this is a sentence or a search term, never a host.
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }

        // Peeling is ordered: scheme first (it can contain `@` and `:` itself), then the path
        // (which can contain `@`), and only then userinfo and port within what is left.
        var authority = trimmed
        if let scheme = authority.range(of: "://") {
            authority = String(authority[scheme.upperBound...])
        }
        authority = String(authority.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        // Userinfo: the credentials before the final `@` are not part of the site's identity.
        if let at = authority.lastIndex(of: "@") {
            authority = String(authority[authority.index(after: at)...])
        }

        // A bracketed IPv6 literal keeps its colons; anything else ends at the port.
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            return finalise(String(authority[authority.index(after: authority.startIndex)..<close]))
        }
        if let colon = authority.firstIndex(of: ":") {
            authority = String(authority[authority.startIndex..<colon])
        }
        return finalise(authority)
    }

    private static func finalise(_ authority: String) -> String? {
        var host = authority.lowercased()
        // `www.` is a convention that this host serves the web, not part of its identity.
        if host.hasPrefix("www.") { host.removeFirst(4) }
        // A trailing dot is the DNS root and names the same host.
        while host.hasSuffix(".") { host.removeLast() }

        // IDN: a person types the name they can read (`bücher.example`), but the page they then
        // load has the **punycode** spelling, because Foundation encodes the host when it parses
        // the URL. Storing the Unicode spelling would produce an entry this function happily
        // accepts and which can never match anything — the worst kind of rule, because it looks
        // like it works. Round-tripping through `URL` reaches the same spelling the matcher sees,
        // and that is the only spelling that can match.
        if host.contains(where: { !$0.isASCII }) {
            if let encoded = URL(string: "https://\(host)")?.host(), !encoded.isEmpty {
                host = encoded.lowercased()
            }
        }

        guard !host.isEmpty else { return nil }
        guard !host.hasPrefix(".") else { return nil }
        // `localhost` is the one single-label host that is genuinely a host. Everything else
        // without a dot is a typo or a bare search term.
        if host == "localhost" { return host }
        guard host.contains(".") else { return nil }
        return host
    }

    /// Normalises and appends if not already present. Returns whether it was added.
    @discardableResult
    public mutating func addBlockedHost(_ raw: String) -> Bool {
        guard let host = Self.normaliseHost(raw) else { return false }
        // Compare on the normalised form so an entry hand-edited into the file as `Example.com`
        // still counts as the same host rather than producing a duplicate.
        guard !additionalBlockedHosts.compactMap(Self.normaliseHost).contains(host) else { return false }
        additionalBlockedHosts.append(host)
        return true
    }

    @discardableResult
    public mutating func addAllowedHost(_ raw: String) -> Bool {
        guard let host = Self.normaliseHost(raw) else { return false }
        guard !allowedHosts.compactMap(Self.normaliseHost).contains(host) else { return false }
        allowedHosts.append(host)
        return true
    }

    /// Returns whether anything was removed, so the caller can avoid a pointless write.
    @discardableResult
    public mutating func removeBlockedHost(_ host: String) -> Bool {
        let target = Self.normaliseHost(host) ?? host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return false }
        let before = additionalBlockedHosts.count
        additionalBlockedHosts.removeAll { Self.normaliseHost($0) == target || $0 == target }
        return additionalBlockedHosts.count != before
    }

    @discardableResult
    public mutating func removeAllowedHost(_ host: String) -> Bool {
        let target = Self.normaliseHost(host) ?? host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return false }
        let before = allowedHosts.count
        allowedHosts.removeAll { Self.normaliseHost($0) == target || $0 == target }
        return allowedHosts.count != before
    }
}

// MARK: - SearchEngine decoding

extension BrowserSettings.SearchEngine {
    /// Falls back to the default engine on a value this build does not know.
    ///
    /// A file written by a *newer* build may name an engine that was added after this one. That
    /// is not a reason to discard the person's homepage and blocklist along with it, which is
    /// what letting the throw escape the whole document would do.
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BrowserSettings.SearchEngine(rawValue: raw) ?? .duckDuckGo
    }
}

/// Settings on disk.
///
/// The same snapshot envelope as `HistoryStore`/`DownloadStore`, for the same reason: one file,
/// one shape, and a `load` that is total. A browser that refuses to start because its settings
/// file is malformed is worse than one that starts on defaults — the file is a convenience, and
/// the person can always change the setting again.
public struct SettingsStore: Sendable {

    public struct Snapshot: Codable, Sendable {
        public var settings: BrowserSettings
        public init(settings: BrowserSettings) { self.settings = settings }
    }

    public let fileURL: URL
    public private(set) var settings: BrowserSettings

    public init(fileURL: URL, settings: BrowserSettings = .default) {
        self.fileURL = fileURL
        self.settings = settings
    }

    /// Tolerates a missing or corrupt file by returning `.default` — never throws, never traps.
    public static func load(from fileURL: URL) -> SettingsStore {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
        else {
            return SettingsStore(fileURL: fileURL)
        }
        return SettingsStore(fileURL: fileURL, settings: snapshot.settings)
    }

    /// Replaces the settings and writes them out.
    ///
    /// The in-memory value is updated *before* the write so a failure to persist does not
    /// silently revert what the person just chose; the thrown error is the caller's cue to
    /// report that it will not survive a relaunch.
    public mutating func update(_ settings: BrowserSettings) throws {
        self.settings = settings
        try save()
    }

    public func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(Snapshot(settings: settings))
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw StoreError.writeFailed("\(error)")
        }
    }
}
