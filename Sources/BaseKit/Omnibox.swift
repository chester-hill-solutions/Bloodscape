import Foundation

/// Turns whatever a person typed into a URL.
///
/// This is in `BaseKit` rather than in the UI because it is the one part of the address bar
/// with real logic and real edge cases, and it is far easier to get right with tests than by
/// typing into a running browser. The heuristics mirror what browsers converged on:
///
///   * an explicit scheme is honoured as-is;
///   * something that *looks like* a host gets `https://` (and `http://` for loopback, which
///     almost never speaks TLS in development);
///   * everything else is a search.
///
/// Note the deliberate asymmetry: we guess a scheme far more readily than we guess "this is a
/// search", because a wrong search is recoverable and a wrong navigation is confusing.
public enum Omnibox {

    /// Where searches go. A single default, no engine picker yet (M3 scope).
    public static let defaultSearchTemplate = "https://duckduckgo.com/?q=%s"

    public enum Result: Equatable {
        case url(URL)
        case search(URL)
    }

    public static func resolve(
        _ input: String,
        searchTemplate: String = defaultSearchTemplate
    ) -> Result? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. An explicit scheme is a statement of intent; do not second-guess it.
        if let scheme = scheme(of: trimmed), !scheme.isEmpty {
            if let url = URL(string: trimmed) { return .url(url) }
        }

        // 2. Anything with whitespace is prose, not a host.
        if trimmed.contains(" ") {
            return searchResult(for: trimmed, template: searchTemplate)
        }

        // 3. `localhost` and bare `host:port` are development addresses and speak plain HTTP.
        if isLoopback(trimmed) {
            if let url = URL(string: "http://\(trimmed)") { return .url(url) }
        }

        // 4. A dotted host with no spaces, e.g. `example.com/path`. Note this includes things
        //    like `1.2` — the cost of a wrong guess here is a failed load, which is visible and
        //    correctable, whereas refusing to treat it as a host would break real intranet names.
        if looksLikeHost(trimmed) {
            if let url = URL(string: "https://\(trimmed)") { return .url(url) }
        }

        // 5. Otherwise: search.
        return searchResult(for: trimmed, template: searchTemplate)
    }

    /// The convenience the UI actually calls.
    public static func url(
        for input: String,
        searchTemplate: String = defaultSearchTemplate
    ) -> URL? {
        guard let result = resolve(input, searchTemplate: searchTemplate) else { return nil }
        switch result {
        case .url(let url), .search(let url): return url
        }
    }

    /// Ranked suggestion entries from history + open tabs for the given query.
    ///
    /// This mirrors the same ranking used by ``BrowserQuickSearch`` (the quick‑switch
    /// palette) so that the omnibox and the palette share identical suggestion
    /// behaviour — typing “three characters of a site visited yesterday” should
    /// surface the same match in both places. An empty query has nothing to rank
    /// and yields no suggestions; the view owns the "show recents when focused"
    /// concern rather than this pure resolver.
    public static func suggest(
        _ query: String,
        entries: [BrowserQuickSearchEntry],
        limit: Int = BrowserQuickSearch.maximumResults
    ) -> [BrowserQuickSearchEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return BrowserQuickSearch.search(trimmed, entries: entries, limit: limit)
    }

    /// The text to show in the address bar for a URL — schemes and trailing slashes are noise.
    public static func displayString(for url: URL?) -> String {
        guard let url else { return "" }
        // The engine's own blank page is not something a person navigated to, so it does not belong
        // in the address bar: "about:blank" there reads like an address they typed. A new tab shows
        // an empty bar.
        if url.absoluteString == "about:blank" { return "" }
        var text = url.absoluteString
        for prefix in ["https://", "http://"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// Whether the address bar should show a trust signal, rather than the neutral one.
    ///
    /// Deliberately narrow: `https` is the only scheme that earns the lock. `file:`, `about:` and
    /// `data:` are not "secure" in any sense a person should read as *safe*, and a scheme we do not
    /// recognise gets the neutral mark rather than a guess — a browser that shows a reassuring icon it
    /// has not earned teaches the person not to look at the icon at all.
    public static func isSecure(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "https"
    }

    // MARK: Heuristics

    private static func scheme(of input: String) -> String? {
        guard let colon = input.firstIndex(of: ":") else { return nil }
        let candidate = String(input[input.startIndex..<colon]).lowercased()
        // A scheme is alphabetic, short, and starts with a letter.
        guard !candidate.isEmpty,
              candidate.count <= 20,
              candidate.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }),
              candidate.first?.isLetter == true
        else { return nil }

        // `foo://` is unambiguous.
        let after = input.index(after: colon)
        if after < input.endIndex, input[after] == "/" { return candidate }

        // Otherwise only a *known* scheme counts.
        //
        // This is the guard that matters: "short and alphabetic" alone does **not** exclude
        // `localhost:3000`, which is how the first version of this shipped a bug that a test
        // caught. `example.com:8443` is likewise a host and port, not a scheme.
        return knownSchemes.contains(candidate) ? candidate : nil
    }

    /// Schemes we treat as explicit even without `//`. `about:blank` and `mailto:` have no
    /// authority component, so the `//` test cannot identify them.
    private static let knownSchemes: Set<String> = [
        "http", "https", "file", "about", "data", "blob", "mailto", "ftp", "ws", "wss",
        "chrome", "chrome-extension", "view-source", "javascript",
        "cefswift", "crab",
    ]

    private static func isLoopback(_ input: String) -> Bool {
        let host = input.split(separator: "/").first.map(String.init) ?? input
        let name = host.split(separator: ":").first.map(String.init) ?? host
        return name == "localhost" || name == "127.0.0.1" || name == "::1" || name.hasSuffix(".local")
    }

    private static func looksLikeHost(_ input: String) -> Bool {
        let host = input.split(separator: "/").first.map(String.init) ?? input
        let name = host.split(separator: ":").first.map(String.init) ?? host
        guard name.contains(".") else { return false }
        guard !name.hasPrefix("."), !name.hasSuffix(".") else { return false }
        // A TLD is alphabetic; this rejects `1.2` while accepting `example.com`.
        guard let tld = name.split(separator: ".").last, tld.allSatisfy(\.isLetter) else { return false }
        return !name.contains(" ")
    }

    private static func searchResult(for query: String, template: String) -> Result? {
        let encoded = query.addingPercentEncoding(
            withAllowedCharacters: CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        ) ?? query
        let filled = template.contains("%s")
            ? template.replacingOccurrences(of: "%s", with: encoded)
            : template + encoded
        guard let url = URL(string: filled) else { return nil }
        return .search(url)
    }
}
