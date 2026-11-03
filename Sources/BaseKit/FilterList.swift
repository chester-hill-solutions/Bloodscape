import Foundation

/// One decision the matcher can make about a request.
///
/// Three kinds only, because three kinds are what a hand-written list needs and what can be
/// matched without pulling in a filter engine. Adblock's full grammar (wildcards, options,
/// regular expressions) is deliberately absent: an unsupported pattern is a rule that never
/// matches, which under-blocks. That is the safe direction to fail in — over-blocking breaks
/// sites a user is actually trying to read, which is far worse than an ad slipping through.
public struct FilterRule: Codable, Sendable, Equatable {
    public enum Kind: Codable, Sendable, Equatable {
        /// The host is exactly this. `apple.com` does not cover `store.apple.com`.
        case host(String)
        /// This host or any subdomain of it, on **dot boundaries**. `tracker.com` covers
        /// `tracker.com` and `ads.tracker.com`, but nothing that merely ends with the text.
        case hostSuffix(String)
        /// A literal substring of the full absolute URL, host and path and query included.
        case contains(String)
    }

    public let kind: Kind
    /// `@@` — an allow rule. Exceptions beat every block rule, no matter which is more specific.
    public let isException: Bool

    public init(kind: Kind, isException: Bool = false) {
        self.kind = kind
        self.isException = isException
    }
}

/// An ordered set of blocking and allowing rules, and the matcher that consults them.
///
/// The whole value of this type is the *boundary* of what it matches. A matcher that over-blocks
/// takes real sites down with it — the classic failure is a suffix rule implemented with a bare
/// `hasSuffix`, so that a rule for `tracker.com` also swallows `nottracker.com` and
/// `tracker.com.evil.net`. Every host comparison here works on dot boundaries for that reason.
///
/// The other half of the contract is what is *never* blocked: loopback and IP literals. A
/// blocklist is user data and will eventually contain something wrong; when it does, the local
/// dev server and `localhost` must still answer, and a bare address has no hostname for a
/// hostname rule to legitimately claim.
public struct FilterList: Codable, Sendable, Equatable {

    private var storedRules: [FilterRule]

    public init(rules: [FilterRule] = []) {
        self.storedRules = rules
    }

    /// Read-only on purpose: the list is a value, and handing out a mutable array would let a
    /// caller mutate the rules after `ruleCount`/`isEmpty` had been observed.
    public var rules: [FilterRule] { storedRules }
    public var ruleCount: Int { storedRules.count }
    public var isEmpty: Bool { storedRules.isEmpty }

    // MARK: Codable
    //
    // Written out rather than synthesised so the on-disk key is `rules`, not the private storage
    // name. Renaming the storage property must not invalidate files already on disk.

    private enum CodingKeys: String, CodingKey {
        case rules
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.storedRules = try container.decode([FilterRule].self, forKey: .rules)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(storedRules, forKey: .rules)
    }

    // MARK: Matching

    /// Whether a navigation to `url` should be cancelled.
    ///
    /// Returns `false` for anything that is not an `http(s)` page, anything with no host, and any
    /// host that is loopback or an IP literal — see `isNeverBlockable`. A `URL` that
    /// `URL(string:)` refused to build is not reachable either, so it is never blocked.
    public func shouldBlock(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        // `host()` (not the deprecated `host` property) is nil for non-hierarchical URLs such as
        // `data:`/`about:` and for malformed input like `https://`. No host means no hostname
        // rule can apply, and a `.contains` rule must not be the only thing standing between a
        // user and a page they typed.
        guard let rawHost = url.host(), !rawHost.isEmpty else { return false }
        return shouldBlock(host: rawHost, urlString: url.absoluteString)
    }

    /// Whether the host itself is blocked. `.contains` rules are not consulted: they are defined
    /// over the full URL, and there is no URL here to search. A caller with only a host has only
    /// hostname rules to apply.
    public func shouldBlock(host rawHost: String) -> Bool {
        shouldBlock(host: rawHost, urlString: nil)
    }

    private func shouldBlock(host rawHost: String, urlString: String?) -> Bool {
        guard let host = Self.normalisedHost(rawHost) else { return false }
        guard !Self.isNeverBlockable(host) else { return false }

        var blocked = false
        for rule in storedRules {
            guard Self.matches(rule, host: host, urlString: urlString) else { continue }
            // An exception wins outright, before specificity is even considered. A list author
            // writes `@@ads.tracker.com` precisely because a broader block rule already covers
            // it; making {suffix block, exact block} out-rank the exception would invert the
            // author's intent and break the page they were trying to fix.
            if rule.isException { return false }
            blocked = true
        }
        return blocked
    }

    private static func matches(_ rule: FilterRule, host: String, urlString: String?) -> Bool {
        switch rule.kind {
        case .host(let raw):
            guard let target = normalisedHost(raw) else { return false }
            return host == target

        case .hostSuffix(let raw):
            guard let suffix = normalisedHost(raw) else { return false }
            // Either an exact match, or a genuine subdomain boundary. `hasSuffix("." + suffix)`
            // is the whole trick: it rejects `nottracker.com` (no preceding dot) and
            // `tracker.com.evil.net` (the suffix is not at the end at all).
            return host == suffix || host.hasSuffix("." + suffix)

        case .contains(let needle):
            guard let urlString else { return false }
            guard !needle.isEmpty else { return false }
            // Case-insensitive so a rule pasted from a page in mixed case still matches. The host
            // half of a URL is already case-insensitive by definition, so a case-sensitive
            // substring test would behave differently depending only on where in the URL the
            // needle landed.
            return urlString.lowercased().contains(needle.lowercased())
        }
    }

    // MARK: Host normalisation

    /// The one spelling every host is compared in: trimmed, lowercased, percent-escapes
    /// decoded, trailing root dot dropped, and non-ASCII labels carried as IDNA punycode
    /// (`xn--…`). Returns `nil` for input that cannot be a host at all.
    ///
    /// The trailing dot matters: `ads.tracker.com.` and `ads.tracker.com` are the same name in
    /// DNS (the dot is the root label), and a resolver will happily reach the site. Comparing
    /// them as different strings is exactly how a block rule silently stops working.
    ///
    /// The punycode step is what keeps matching *whole*: the spelling Foundation reports for a
    /// Unicode host has already changed once between toolchains — `URL.host()` used to hand out
    /// punycode (`xn--bcher-kva.example`) and now hands out percent-encoding
    /// (`b%C3%BCcher.example`), while a URL whose host was *typed* in punycode still arrives as
    /// punycode. A matcher that inherits whatever the parser emits therefore matches only when
    /// the rule and the URL happen to be spelled the same way — which neither the list author
    /// nor the person typing the address controls, and which is how an accepted entry silently
    /// stops firing. So this function owns the canonical form instead of borrowing one.
    ///
    /// Punycode is the chosen form because it is *the* ASCII spelling of the same DNS name —
    /// the one a resolver, a TLS certificate, and an older build of this app all see — so
    /// `bücher.example`, `b%C3%BCcher.example` (either hex case), and `xn--bcher-kva.example`
    /// all fold to the last of those, and one rule covers the name however it is spelled.
    /// RFC 3492 has been a fixed published algorithm since 2003, which is what makes this
    /// stable where the parser's choice of spelling has already proved it is not.
    static func normalisedHost(_ raw: String) -> String? {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        // Percent-escapes first: a letter, a dot, or the `%` of an IPv6 zone ID can itself be
        // spelled `%42`/`%2E`/`%25`, and the punycode step below needs real characters.
        host = decodingPercentEscapes(host) ?? host
        host = host.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        // The whitespace refusal runs after decoding, so `%20` in a host is rejected exactly
        // as a literal space would be — a sentence with an escape in it is still a sentence.
        guard !host.isEmpty, !host.contains(where: { $0.isWhitespace }) else { return nil }
        // Fast path: an already-ASCII host — the overwhelming case, and every IP literal —
        // is left exactly as it arrived.
        if !host.allSatisfy(\.isASCII) {
            host = host.split(separator: ".", omittingEmptySubsequences: false)
                .map { $0.allSatisfy(\.isASCII) ? String($0) : "xn--" + Punycode.encode(String($0)) }
                .joined(separator: ".")
        }
        return host
    }

    /// Replaces each `%XX` escape (hex digits in either case) with the byte it names.
    ///
    /// Hand-rolled rather than `removingPercentEncoding`, for two reasons. That method returns
    /// `nil` for any stray `%`, and a host may legitimately contain one — an IPv6 zone
    /// identifier such as `fe80::1%en0` — which must survive untouched, so this decode is
    /// lenient: a `%` not followed by two hex digits is kept as written. And the one rule this
    /// function applies — `%` names a byte, RFC 3986 §2.1 — is a published constant, unlike
    /// Foundation's choice of host spelling, which is the toolchain-dependent behaviour this
    /// file is deliberately independent of. Returns `nil` when the decoded bytes are not valid
    /// UTF-8; the caller then keeps the original text, which can only fail to match — the safe
    /// direction.
    static func decodingPercentEscapes(_ host: String) -> String? {
        guard host.contains("%") else { return host }
        let input = Array(host.utf8)
        var decoded: [UInt8] = []
        decoded.reserveCapacity(input.count)
        var index = 0
        while index < input.count {
            if input[index] == 0x25, index + 2 < input.count,
               let high = hexDigit(input[index + 1]), let low = hexDigit(input[index + 2]) {
                decoded.append(high << 4 | low)
                index += 3
            } else {
                decoded.append(input[index])
                index += 1
            }
        }
        return String(bytes: decoded, encoding: .utf8)
    }

    /// One hex digit's numeric value, accepting either case, or `nil` for anything else.
    private static func hexDigit(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    /// Hosts that are never blocked, and never will be.
    ///
    /// Loopback and IP literals have no registrable domain, so a hostname rule that appears to
    /// match one is a mistake in the list — most often a wide suffix rule catching something it
    /// should not. Refusing them outright means a bad user-supplied rule cannot lock someone out
    /// of their own machine.
    static func isNeverBlockable(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        return isIPLiteral(host)
    }

    /// A literal IPv4/IPv6 address, optionally in `[brackets]` as it appears in a URL.
    ///
    /// Written by hand rather than importing `Network`: the check is a dozen lines, it is easy to
    /// test, and it keeps `BaseKit` free of another system framework for one predicate.
    static func isIPLiteral(_ raw: String) -> Bool {
        var text = raw
        if text.hasPrefix("[") && text.hasSuffix("]") {
            text = String(text.dropFirst().dropLast())
        }
        guard !text.isEmpty else { return false }

        if text.contains(":") {
            // No hostname may contain a colon (the port is stripped by `URL.host()`), so a colon
            // is only ever an IPv6 address, optionally with a scope such as `%en0`.
            let allowed = Set("0123456789abcdefABCDEF:.")
            let withoutZone = text.split(separator: "%", maxSplits: 1).first.map(String.init) ?? text
            return !withoutZone.isEmpty && withoutZone.allSatisfy { allowed.contains($0) }
        }

        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return false
            }
            guard let value = Int(part), (0...255).contains(value) else { return false }
        }
        return true
    }

    // MARK: Parsing

    /// Reads the most-used subset of Adblock syntax plus plain hosts-file lines.
    ///
    /// Accepted, one rule per line:
    ///
    ///   * `!` or `#` at the start of a line — a comment, ignored.
    ///   * blank lines — ignored.
    ///   * `@@<anything>` — an exception, which beats every block rule.
    ///   * `||host^` — a host-suffix rule (the `^` separator and a trailing `|` anchor are
    ///     stripped; a rule that still contains `/` or `*` is treated as a substring rule).
    ///   * `0.0.0.0 host` / `127.0.0.1 host` — a hosts-file line; the address is the sink, not
    ///     the rule, so the *following* tokens are the hosts.
    ///   * a bare `host.tld` — an exact-host rule.
    ///   * anything containing `/` — a `.contains` rule over the full URL.
    ///
    /// A line in a shape this parser does not recognise becomes a literal substring rule, which
    /// can only match if that exact text appears in a URL. That fails towards *not* blocking,
    /// which is the deliberate choice: a parser bug should not take a site away from the user.
    public static func parse(_ text: String) -> FilterList {
        var rules: [FilterRule] = []

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("!"), !line.hasPrefix("#") else { continue }

            // Hosts files routinely carry a trailing ` # comment`. A URL fragment never has a
            // space before its `#`, so this cannot eat part of a `.contains` rule.
            if let comment = line.range(of: " #") {
                line = String(line[..<comment.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty else { continue }

            var isException = false
            if line.hasPrefix("@@") {
                isException = true
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty else { continue }

            // Adblock's domain-suffix anchor.
            if line.hasPrefix("||") {
                var inner = String(line.dropFirst(2))
                while inner.hasSuffix("^") || inner.hasSuffix("|") { inner.removeLast() }
                inner = inner.trimmingCharacters(in: .whitespaces)
                guard !inner.isEmpty else { continue }
                if inner.contains("/") || inner.contains("*") {
                    rules.append(FilterRule(kind: .contains(inner), isException: isException))
                } else if let host = normalisedHost(inner) {
                    rules.append(FilterRule(kind: .hostSuffix(host), isException: isException))
                }
                continue
            }

            let tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)

            // Hosts-file line: the leading address is the blackhole, the hosts follow it.
            if tokens.count >= 2, isIPLiteral(tokens[0]) {
                for token in tokens.dropFirst() where isPlausibleHostname(token) {
                    rules.append(FilterRule(kind: .host(normalisedHost(token) ?? token),
                                            isException: isException))
                }
                continue
            }

            if tokens.count == 1 {
                let token = tokens[0]
                if token.contains("/") {
                    rules.append(FilterRule(kind: .contains(token), isException: isException))
                } else if isPlausibleHostname(token), token.contains("."),
                          let host = normalisedHost(token) {
                    // A bare word is only a host if it looks like one: a stray token such as
                    // `ads`, or a bare IP literal, must not become a rule of its own.
                    rules.append(FilterRule(kind: .host(host), isException: isException))
                }
                continue
            }

            // More than one token and no leading address: not a shape we understand. Keep it as
            // a substring rule; with spaces in it, it will not match a URL, so it under-blocks
            // rather than over-blocks.
            rules.append(FilterRule(kind: .contains(line), isException: isException))
        }

        return FilterList(rules: rules)
    }

    /// A token that could name a host: no whitespace, no wildcard, only hostname characters, and
    /// not an IP literal. Deliberately permissive about single-label names, because hosts files
    /// and `localhost`-style entries use them.
    static func isPlausibleHostname(_ raw: String) -> Bool {
        var token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A trailing dot is the DNS root label and is legal; normalisation drops it either way.
        if token.hasSuffix(".") { token.removeLast() }
        guard !token.isEmpty else { return false }
        guard !token.contains("*"), !token.contains(":"), !token.contains("/") else { return false }
        if isIPLiteral(token) { return false }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-_")
        guard token.lowercased().allSatisfy({ allowed.contains($0) }) else { return false }
        // Every dot-separated label must be non-empty, so `example..com` and `.com` are rejected.
        let labels = token.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { !$0.isEmpty }
    }

    // MARK: Bundled list

    /// A deliberately short, hard-coded list of well-known ad and tracker hosts.
    ///
    /// This is not a subscription engine, and v1 does not ship one. Real blocklists have tens of
    /// thousands of rules and need periodic updates; a stale in-binary copy would be both huge
    /// and wrong. So this is a curated set of names that are unambiguously advertising or
    /// analytics infrastructure — no CDNs, no first-party domains a site needs to function, and
    /// no exceptions. Users extend it from settings, which is where a real list will live later.
    public static func bundled() -> FilterList {
        let suffixes = [
            "2mdn.net",
            "adform.net",
            "adnxs.com",
            "adroll.com",
            "adsafeprotected.com",
            "adsrvr.org",
            "advertising.com",
            "amazon-adsystem.com",
            "appnexus.com",
            "bidswitch.net",
            "bluekai.com",
            "casalemedia.com",
            "contextweb.com",
            "criteo.com",
            "criteo.net",
            "doubleclick.net",
            "exelator.com",
            "flashtalking.com",
            "google-analytics.com",
            "googleadservices.com",
            "googlesyndication.com",
            "googletagmanager.com",
            "googletagservices.com",
            "gumgum.com",
            "hotjar.com",
            "indexww.com",
            "lijit.com",
            "mathtag.com",
            "moatads.com",
            "openx.net",
            "outbrain.com",
            "pubmatic.com",
            "quantserve.com",
            "rubiconproject.com",
            "scorecardresearch.com",
            "sharethrough.com",
            "smartadserver.com",
            "sovrn.com",
            "taboola.com",
            "teads.tv",
            "turn.com",
            "tynt.com",
            "yieldmo.com",
        ]
        return FilterList(rules: suffixes.map { FilterRule(kind: .hostSuffix($0)) })
    }

    /// Assembles the blocklist from a person's settings.
    ///
    /// The master switch short-circuits first: with blocking off the list is empty, so the
    /// person's own host entries do not keep silently blocking after they turned the feature off.
    /// Exceptions are carried as rules rather than as a second list the matcher consults, because
    /// that is what lets them win *inside* the matcher — a separate check is something a later
    /// code path can forget to make.
    ///
    /// Lives here rather than in the controller so the one shared settings box can compile it once
    /// for every window: a per-window compiled copy went stale when another window changed a rule.
    public static func compiled(for settings: BrowserSettings) -> FilterList {
        guard settings.blocksAdsAndTrackers else { return FilterList() }
        var rules = bundled().rules

        // Every stored host is re-validated through the same function the settings field uses.
        // The lists are ordinary JSON on disk, so a hand-edit could otherwise put `"com"` here and
        // silently turn one line into "block the entire .com TLD" — the highest-consequence way
        // this feature can be wrong, and the one a person is least likely to connect to the cause.
        rules += settings.additionalBlockedHosts.compactMap(BrowserSettings.normaliseHost).map {
            FilterRule(kind: .hostSuffix($0), isException: false)
        }
        rules += settings.allowedHosts.compactMap(BrowserSettings.normaliseHost).map {
            FilterRule(kind: .hostSuffix($0), isException: true)
        }
        return FilterList(rules: rules)
    }
}

// MARK: - Punycode

/// RFC 3492 punycode, the encoding direction only.
///
/// Written by hand because no system API converts one host label to punycode on its own:
/// `URL` and `URLComponents` hand back whatever host spelling the current toolchain's parser
/// chose — punycode on some, percent-encoding on others — and inheriting that spelling is
/// precisely the toolchain-dependent behaviour `FilterList.normalisedHost` exists to get away
/// from. The algorithm is a published constant (RFC 3492, unchanged since 2003), small enough
/// to own outright, and keeping it here means both sides of every comparison — rule text and
/// URL host — cross the same bridge to the canonical form.
///
/// Decoding is deliberately absent: hosts are compared, never displayed, and a label that
/// already starts `xn--` is already in the canonical form, so there is nothing to decode *to*.
private enum Punycode {

    private static let base = 36
    private static let tMin = 1
    private static let tMax = 26
    private static let skew = 38
    private static let damp = 700
    private static let initialBias = 72
    private static let initialN: UInt32 = 128

    /// The digit alphabet of a generalized variable-length integer: 0–25 as `a`–`z`, 26–35 as
    /// `0`–`9`, exactly the table in RFC 3492 §5.
    private static let digits = Array("abcdefghijklmnopqrstuvwxyz0123456789")

    private static func digit(_ value: Int) -> Character {
        digits[value]
    }

    /// The bias adaptation of RFC 3492 §6.1, verbatim in spirit as in letter.
    private static func adapt(_ delta: Int, numPoints: Int, firstTime: Bool) -> Int {
        var delta = firstTime ? delta / damp : delta / 2
        delta += delta / numPoints
        var k = 0
        while delta > (base - tMin) * tMax / 2 {
            delta /= base - tMin
            k += base
        }
        return k + (base - tMin + 1) * delta / (delta + skew)
    }

    /// The encoding procedure of RFC 3492 §6.3. The label must already be lowercased: RFC 3492
    /// can also preserve case, but hostnames are case-insensitive, so the caller folds case
    /// first and every "case flags" bit here is clear — the simple flow, no bookkeeping.
    static func encode(_ label: String) -> String {
        let scalars = Array(label.unicodeScalars)
        // The basic (ASCII) code points are copied up front; only the rest are encoded.
        var output = String(String.UnicodeScalarView(scalars.filter { $0.value < initialN }))
        let basicCount = output.count
        if basicCount > 0 { output.append("-") }

        var handled = basicCount
        var n = initialN
        var delta = 0
        var bias = initialBias
        while handled < scalars.count {
            // The smallest code point not yet handled; every unhandled one is >= n, so this
            // cannot be empty while the loop condition holds.
            let m = scalars.lazy.map(\.value).filter { $0 >= n }.min()!
            delta += Int(m - n) * (handled + 1)
            n = m
            for scalar in scalars where scalar.value <= n {
                if scalar.value < n {
                    delta += 1
                } else {
                    // delta as a generalized variable-length integer (RFC 3492 §3.3).
                    var q = delta
                    var k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t { break }
                        output.append(digit(t + (q - t) % (base - t)))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(digit(q))
                    bias = adapt(delta, numPoints: handled + 1, firstTime: handled == basicCount)
                    delta = 0
                    handled += 1
                }
            }
            delta += 1
            n += 1
        }
        return output
    }
}
