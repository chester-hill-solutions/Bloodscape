import Foundation

/// A navigation that landed on a bot challenge or a refusal rather than the page the agent asked for.
///
/// The three kinds exist because the correct next action differs, and an agent that cannot tell them
/// apart reasons about the interstitial as content, retries, and burns turns:
///
/// - ``Kind/nonInteractive`` — the browser clears it itself; wait briefly and read again.
/// - ``Kind/interactive`` — only a person should answer it; never touch it, report blocked, hand off.
/// - ``Kind/block`` — the site refused the visit; retrying makes it worse.
///
/// Detection is a pure function over the page's own title and text: no network request, no script,
/// no mutation. It is **conservative by construction** — generic phrases count only on short pages,
/// so an article discussing CAPTCHAs is not classified as one. A miss costs a turn; a false positive
/// costs a wait or a needless handoff.
public struct PageChallenge: Sendable, Equatable, Codable {

    public enum Kind: String, Sendable, Codable {
        case nonInteractive = "non-interactive"
        case interactive
        case block
    }

    public var kind: Kind
    /// The phrase that matched, so a person can see why the page was classified.
    public var signal: String
    /// What the caller should do next, in one sentence.
    public var action: String
    /// Set when the read waited for a non-interactive challenge and it did not clear.
    public var waitedMs: Int?

    public init(kind: Kind, signal: String, action: String, waitedMs: Int? = nil) {
        self.kind = kind
        self.signal = signal
        self.action = action
        self.waitedMs = waitedMs
    }

    public func waited(_ milliseconds: Int) -> PageChallenge {
        var copy = self
        copy.waitedMs = milliseconds
        return copy
    }
}

public enum PageChallengeDetector {

    private struct Signal {
        var phrase: String
        var kind: PageChallenge.Kind
        /// A generic phrase is only evidence on a short page. A vendor marker is evidence anywhere.
        var shortPageOnly: Bool
    }

    // Order matters: a block page can also mention "cloudflare", so the refusal wins; an interactive
    // challenge is more specific than the generic "just a moment" it may sit behind.
    private static let signals: [Signal] = [
        Signal(phrase: "attention required! | cloudflare", kind: .block, shortPageOnly: false),
        Signal(phrase: "request unsuccessful. incapsula", kind: .block, shortPageOnly: false),
        Signal(phrase: "you don't have permission to access", kind: .block, shortPageOnly: false),
        Signal(phrase: "access denied", kind: .block, shortPageOnly: true),
        Signal(phrase: "403 forbidden", kind: .block, shortPageOnly: true),
        Signal(phrase: "please verify you are a human", kind: .interactive, shortPageOnly: false),
        Signal(phrase: "verify you are human", kind: .interactive, shortPageOnly: true),
        Signal(phrase: "i'm not a robot", kind: .interactive, shortPageOnly: true),
        Signal(phrase: "our systems have detected unusual traffic", kind: .interactive, shortPageOnly: false),
        Signal(phrase: "unusual traffic", kind: .interactive, shortPageOnly: true),
        Signal(phrase: "px-captcha", kind: .interactive, shortPageOnly: false),
        Signal(phrase: "captcha", kind: .interactive, shortPageOnly: true),
        Signal(phrase: "checking your browser", kind: .nonInteractive, shortPageOnly: false),
        Signal(phrase: "enable javascript and cookies to continue", kind: .nonInteractive, shortPageOnly: false),
        Signal(phrase: "ddos protection by", kind: .nonInteractive, shortPageOnly: false),
        Signal(phrase: "cf-chl", kind: .nonInteractive, shortPageOnly: false),
        Signal(phrase: "just a moment", kind: .nonInteractive, shortPageOnly: true),
    ]

    /// A page under this size is an interstitial candidate; a longer page that merely mentions a
    /// challenge phrase is read as content by a person too.
    static let shortPageBytes = 2_000

    /// `nil` means "no evidence of a challenge", not "the page is ordinary": this is a classifier,
    /// not a proof. Callers must keep the page's own text as the authority on what it says.
    public static func detect(title: String, text: String, totalBytes: Int? = nil) -> PageChallenge? {
        let haystack = (title + "\n" + text).lowercased()
        // The page's own length, not the returned prefix: a long article read with a small budget
        // must not look like a short interstitial and match a generic phrase.
        let shortPage = (totalBytes ?? text.utf8.count) < shortPageBytes
        for signal in signals {
            guard haystack.contains(signal.phrase) else { continue }
            guard !signal.shortPageOnly || shortPage else { continue }
            return PageChallenge(kind: signal.kind, signal: signal.phrase, action: action(for: signal.kind))
        }
        return nil
    }

    private static func action(for kind: PageChallenge.Kind) -> String {
        switch kind {
        case .nonInteractive:
            "Wait briefly and read again; the browser should clear this itself."
        case .interactive:
            "Do not interact. Report blocked and ask the person to take over."
        case .block:
            "Stop: the site refused the visit, and retrying will not help."
        }
    }
}
