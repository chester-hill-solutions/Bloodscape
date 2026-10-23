import AppKit
import Foundation

/// A page open in a live engine.
///
/// Note what is *not* here: no CEF types, no `CefBrowser`, no runtime-style concepts. The only
/// non-`Foundation` type crossing the seam is `NSView`, and AppKit is deliberately allowed —
/// the seam exists to keep the *engine* swappable (`ARCHITECTURE.md` §1), not to be
/// platform-agnostic.
@MainActor
public protocol EngineTab: AnyObject, Identifiable {
    var id: EngineTabID { get }
    var profileID: EngineProfileID { get }
    var state: EngineNavigationState { get }
    var delegate: (any EngineTabDelegate)? { get set }

    /// The view the engine renders into.
    ///
    /// Callers may only add it to a hierarchy and size it. They must not assume its class, or
    /// who created it — the engine may hand back a child view it manages itself.
    var view: NSView { get }

    func load(_ url: URL)
    func reload(ignoringCache: Bool)
    func stopLoading()
    func goBack()
    func goForward()
    func setZoom(_ level: Double)
    func toggleDevTools()

    /// Finds `text` in the page, in the given direction, or ends a find session when `text` is empty.
    ///
    /// **There is no result callback**, and that is the whole shape of this verb: a caller cannot
    /// learn how many matches there were or which one is current, so a UI built on it must offer
    /// *next* and *previous* rather than a count — "2 of 7" is not obtainable and must not be implied.
    /// `forward` is explicit because "find" alone cannot say which way to move, and only the caller
    /// knows whether the person asked to go on or back.
    ///
    /// Dismissal is the same verb with empty `text`. The kit exposes **no `StopFinding`**, so this is
    /// the closest available thing and is **best effort**: it asks the engine to end the session, and
    /// nothing at this seam can observe whether the highlight actually cleared.
    func find(_ text: String, forward: Bool, matchCase: Bool)

    /// Whether the page's audio is muted.
    ///
    /// A *setting*, not an indicator — and the distinction is deliberate. The kit exposes mute but no
    /// "is playing" signal, so there is no audible-in-page state for a caller to read, and a property
    /// that meant "is playing" would be invented. This reports the switch, which is the only thing the
    /// engine actually knows.
    var isMuted: Bool { get }

    /// Mutes or unmutes the page's audio.
    func setMuted(_ muted: Bool)

    /// Fire-and-forget script execution.
    ///
    /// Deliberately *not* `async -> String?`: the underlying kit exposes no completion form, so a
    /// returning variant would silently yield nil and every caller would have to distrust it.
    /// Result-returning reads are ``requestPageText(maxBytes:timeout:)``, and they are written the
    /// other way round — the page *reports* rather than returns, see below.
    func evaluateJavaScript(_ script: String)

    /// The page's own rendered text, or `nil` if it could not be read.
    ///
    /// **The only engine read that returns a value**, and it can only be written this way. A script
    /// evaluated through ``evaluateJavaScript(_:)`` cannot return anything across the seam, so the
    /// direction is inverted: the engine asks the page to *report itself*, and the page sends its text
    /// back over a channel the engine owns — which one is the backend's business, and is documented
    /// where it is chosen rather than here. The result is the page's own account of itself: text
    /// authored by the page, which is why every caller must label it as page content and never as fact
    /// (`AGENT-SURFACE.md` §11).
    ///
    /// `timeout` is not optional, and the implementation must honour it: a page that has no reporting
    /// channel, one that never answers, and one that deliberately swallows the request must all
    /// produce `nil` rather than an awaiter that never resumes. `nil` is also the answer for a backend
    /// that cannot read pages at all — the default implementation below — so the caller decides what
    /// that means instead of classifying a throw it did not expect.
    ///
    /// `maxBytes` caps the returned text **in UTF-8 bytes**, not characters — bytes are what the cap
    /// is actually for (a tool result crosses a socket and lands in a client's memory), and a
    /// character count would bound neither. The engine reports whether it had to cut the text, so a
    /// caller can say "this is a prefix" instead of implying it has the whole page.
    func requestPageText(maxBytes: Int, timeout: Duration) async -> EnginePageText?

    /// The page's own structure — its title, language, headings and links — or `nil` if it could not be
    /// read.
    ///
    /// The **second** engine read that returns a value, and the second use of the console channel
    /// ``requestPageText(maxBytes:timeout:)`` proved: a script the engine evaluates makes the page
    /// *report itself*, and the report comes back over a channel the engine owns. The reversal, the
    /// nonce and the timeout all work the same way. What differs is the *framing*, and the difference is
    /// the whole reason this verb is separate — see ``EngineDistilledDOMReport``.
    ///
    /// `maxNodes` bounds the **structure**, not bytes: the script walks the DOM and stops once it has
    /// considered that many nodes, reporting honestly whether it stopped early. That is deliberately the
    /// opposite of ``requestPageText(maxBytes:timeout:)``'s byte cap, because truncating JSON yields
    /// invalid JSON, and a caller cannot tell a half-parsed report from a short page.
    func requestDistilledDOM(maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM?

    func close()
}

/// What a page said about itself, via ``EngineTab/requestPageText(maxBytes:timeout:)``.
///
/// A value type rather than a bare `String`, for one reason: truncation has to be *sayable*. A
/// caller that receives a bare string cannot tell "the page is 4 000 characters long" from "we
/// stopped reading at 4 000", and an agent that believes it has the whole page when it has a prefix
/// will draw the wrong conclusion from it.
public struct EnginePageText: Sendable, Equatable {
    /// The page's text, capped at the requested byte budget.
    public var text: String
    /// Whether the page had more text than the budget allowed, so `text` is a prefix.
    ///
    /// Truncation is decided in bytes, and by *comparison* rather than by trusting the page: the read
    /// asks the page for one more character than the budget allows, and a character is never fewer
    /// than a byte, so receiving more than the budget is proof there was more to have.
    public var isTruncated: Bool

    public init(text: String, isTruncated: Bool) {
        self.text = text
        self.isTruncated = isTruncated
    }
}

extension EngineTab {
    /// Default: **this backend cannot read a page**, and says so by returning `nil`.
    ///
    /// A default rather than a requirement, for the same reason ``EngineTabDelegate``'s members have
    /// defaults: a backend that has no way to answer should not have to write a method that lies, and
    /// every existing conformer — including the test double — keeps compiling while being honest
    /// about what it can do. The CEF backend overrides it; see `CefEngineTab`.
    public func requestPageText(maxBytes: Int, timeout: Duration) async -> EnginePageText? { nil }

    /// Default: **this backend cannot read a page's structure**, and says so by returning `nil`.
    ///
    /// A default rather than a requirement, for the same reason ``requestPageText(maxBytes:timeout:)``
    /// has one: a backend with no way to answer should not have to write a method that lies, and every
    /// existing conformer — including the test double — keeps compiling while being honest about what it
    /// can do. The CEF backend overrides it; see `CefEngineTab`.
    public func requestDistilledDOM(maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM? { nil }

    /// Default: **this backend cannot search a page**, so this does nothing.
    ///
    /// A default rather than a requirement, for the same reason the read above has one: a backend that
    /// has no way to answer should not have to write a method that lies, and every existing conformer —
    /// including the test double — keeps compiling while being honest about what it can do. The CEF
    /// backend overrides it; see `CefEngineTab`.
    public func find(_ text: String, forward: Bool, matchCase: Bool) {}

    /// Defaults: **this backend cannot mute**, so it reports unmuted and ignores the setter.
    ///
    /// Both halves are the honest answer rather than a lie: ``isMuted`` says `false` — nothing is muted,
    /// because this backend has no mute — and ``setMuted(_:)`` does nothing, because a setter that
    /// pretended would leave a caller reporting a state the engine never entered. Same reasoning as the
    /// two defaults above.
    public var isMuted: Bool { false }
    public func setMuted(_ muted: Bool) {}
}

/// A page's report of its own text, as the page sends it.
///
/// The transport is one string, and this is the type that knows how to read and judge it. It lives in
/// the seam rather than in a backend because the *agreement* between the script that writes the
/// string and the code that parses it is the part most likely to break silently — a mismatch looks
/// exactly like a page that never answered, and every symptom points at the page.
///
/// The shape is:
///
///     <sentinel><nonce>:<totalBytes>:<text>
///
/// Only the first two colons are separators: the text is free-form and may contain any character, so
/// the split is bounded rather than greedy. `totalBytes` is the page's own count of its whole text,
/// which is what lets a caller tell "this page is 8 kB" from "we stopped reading at 8 kB".
public struct EnginePageTextReport: Sendable, Equatable {
    /// The marker the injected script prefixes its reports with.
    ///
    /// It exists to pick *our* reports out of the page's ordinary console traffic. The channel is one
    /// a page can write to itself — that is what makes it work where a custom scheme cannot — so the
    /// sentinel is what makes our traffic recognisable, and its absence is what makes everything else
    /// ignorable rather than suspicious.
    public static let sentinel = "__crab_page_text__"

    /// The nonce the read minted, so a report can be matched to the read that asked for it. A stale
    /// report, or one a page invented, carries the wrong nonce and is dropped.
    public var nonce: String
    /// How many bytes the page says its *whole* text is.
    public var totalBytes: Int
    /// The text itself, which may be a prefix of the whole.
    public var text: String

    public init(nonce: String, totalBytes: Int, text: String) {
        self.nonce = nonce
        self.totalBytes = totalBytes
        self.text = text
    }

    /// Parses one report, or `nil` for anything that is not one of ours.
    ///
    /// Deliberately forgiving about the *text* and strict about the *frame*: a report whose nonce or
    /// count is malformed is dropped, because a frame we cannot read is a frame we cannot trust to
    /// belong to a read, while the text is allowed to be any bytes at all — including colons, newlines
    /// and the sentinel itself.
    public static func parse(_ message: String) -> EnginePageTextReport? {
        guard message.hasPrefix(sentinel) else { return nil }
        let body = message.dropFirst(sentinel.count)

        guard let firstColon = body.firstIndex(of: ":") else { return nil }
        let afterNonce = body.index(after: firstColon)
        guard let secondColon = body[afterNonce...].firstIndex(of: ":") else { return nil }

        let nonce = String(body[body.startIndex..<firstColon])
        guard !nonce.isEmpty, let totalBytes = Int(body[afterNonce..<secondColon]) else { return nil }
        return EnginePageTextReport(
            nonce: nonce,
            totalBytes: totalBytes,
            text: String(body[body.index(after: secondColon)...])
        )
    }

    /// The engine's answer for one byte budget.
    ///
    /// Truncation is decided in bytes from **two** signals, because either alone can be wrong: the
    /// page's own count is page-authored and therefore not evidence, and the text that arrived may
    /// itself have been cut short in transit. More than the budget by *either* count means the caller
    /// has a prefix — and saying so is the only honest reading, because the alternative is a caller
    /// that believes it holds a whole page when it holds the first paragraph.
    public func result(maxBytes: Int) -> EnginePageText {
        let arrived = text.utf8.count
        let truncated = totalBytes > maxBytes || arrived > maxBytes
        return EnginePageText(
            text: truncated ? Self.capByBytes(text, maxBytes: maxBytes) : text,
            isTruncated: truncated
        )
    }

    /// The longest UTF-8 prefix that fits a byte budget, with no half-character in it.
    ///
    /// The subtlety cost **two** wrong versions, so it is written down. `String(decoding:as:)` is
    /// *lossy but total*: handed a slice that ends mid-scalar it **repairs** the truncation with
    /// U+FFFD rather than dropping it, so the obvious one-liner puts a `�` in the middle of a page read
    /// — measured: a five-byte cap on `"ééé"` came back as a seven-byte string containing a replacement
    /// character, longer than the budget it existed to enforce. The second idea, backing off one byte
    /// while the result was over budget, is wrong too, and more insidiously: a repaired sequence is
    /// three bytes, so a truncated four-byte character can repair to *exactly* the budget and pass the
    /// check. What works is not repairing at all — `String(bytes:encoding:.utf8)` returns `nil` for
    /// invalid input instead of inventing a character, and is available well below macOS 15
    /// (`String(validating:as:)`, which would say the same thing, needs 15).
    public static func capByBytes(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        let bytes = Array(text.utf8.prefix(maxBytes))

        var end = bytes.count
        // At most three steps back: a UTF-8 sequence is at most four bytes, so only the last one can be
        // incomplete and only one of these four attempts can ever fail the check.
        for _ in 0..<4 {
            guard end > 0 else { return "" }
            if let candidate = String(bytes: bytes[0..<end], encoding: .utf8) { return candidate }
            end -= 1
        }
        return ""
    }
}

/// What a page said about its own structure, via ``EngineTab/requestDistilledDOM(maxNodes:timeout:)``.
///
/// Every field here is page-authored — the title and language a page writes, the headings it declares
/// and the links it offers — which is why a tool result built from this carries `provenance: pageContent`.
/// `nodeCount` and `isTruncated` are the only two facts that are ours, and they are the *read's*, not the
/// page's: see ``EngineDistilledDOMReport``. A value type rather than bare JSON for the same reason
/// ``EnginePageText`` is one — "we stopped at the bound" has to be *sayable*, or a caller that received a
/// partial structure will read it as a complete page.
///
/// `Decodable` and deliberately **not** `Encodable`: the direction is the point — the page reports this to
/// us, we never send it back — and the coding keys are the agreement between the injected script and
/// ``EngineDistilledDOMReport``, which is the part most likely to break silently.
public struct EngineDistilledDOM: Sendable, Equatable, Decodable {
    /// One heading, `level` being 1–6 and `text` the rendered text a person would read.
    public struct Heading: Sendable, Equatable, Decodable {
        public var level: Int
        public var text: String

        public init(level: Int, text: String) {
            self.level = level
            self.text = text
        }
    }

    /// One link: the text a person would click and the **absolute** address it points at.
    public struct Link: Sendable, Equatable, Decodable {
        public var text: String
        public var href: String

        public init(text: String, href: String) {
            self.text = text
            self.href = href
        }
    }

    public var title: String
    public var lang: String?
    public var url: String?
    public var headings: [Heading]
    public var links: [Link]
    /// How many structural nodes the page considered before it stopped — at most the requested bound.
    public var nodeCount: Int
    /// Whether the page had more structure than the bound allowed, so `headings` and `links` are a
    /// prefix.
    ///
    /// Reported by the *page's own script*, which is the only place that can know: the bound is applied
    /// where the DOM is walked, and nothing above the script ever sees the nodes it declined to read.
    public var isTruncated: Bool

    public init(
        title: String,
        lang: String?,
        url: String?,
        headings: [Heading],
        links: [Link],
        nodeCount: Int,
        isTruncated: Bool
    ) {
        self.title = title
        self.lang = lang
        self.url = url
        self.headings = headings
        self.links = links
        self.nodeCount = nodeCount
        self.isTruncated = isTruncated
    }

    enum CodingKeys: String, CodingKey {
        case title, lang, url, headings, links
        case nodeCount = "node_count"
        case isTruncated = "is_truncated"
    }
}

/// A page's report of its own structure, as the page sends it.
///
/// The transport is one string, and this is the type that knows how to read and judge it. It lives in the
/// seam rather than in a backend for the same reason ``EnginePageTextReport`` does: the *agreement*
/// between the script that writes the string and the code that parses it is the part most likely to break
/// silently, and every symptom of a mismatch points at the page.
///
/// The shape is:
///
///     <sentinel><nonce>:<json>
///
/// Only the **first** colon is a separator: everything after the nonce is the page's JSON, which is
/// free-form and may contain colons, braces and the sentinel itself, so the split is bounded rather than
/// greedy.
///
/// There is no count in the frame, and that is the decision that separates this report from
/// ``EnginePageTextReport``. The page-text frame carries a byte total because a byte cap has to be applied
/// to the text *there*; here the **script** enforces the bound and reports `nodeCount`/`isTruncated`
/// *inside* the JSON, so the body is complete or it is nothing. A JSON body is never byte-truncated,
/// because truncating JSON yields invalid JSON — and a frame that does not parse is a **failure** (`nil`
/// at the engine seam, the typed error above it), never a partial answer that reads as a short page.
public struct EngineDistilledDOMReport: Sendable, Equatable {
    /// The marker the injected script prefixes its reports with.
    ///
    /// Distinct from ``EnginePageTextReport/sentinel`` — neither is a prefix of the other — so the two
    /// reads can share one console channel without either mistaking the other's traffic for its own. Like
    /// that sentinel, it exists to pick *our* reports out of the page's ordinary console traffic, so its
    /// absence is what makes everything else ignorable rather than suspicious.
    public static let sentinel = "__crab_distilled_dom__"

    /// The nonce the read minted, so a report can be matched to the read that asked for it. A stale
    /// report, or one a page invented, carries the wrong nonce and is dropped.
    public var nonce: String
    /// The structure the page reported, which parsed in full or not at all.
    public var dom: EngineDistilledDOM

    public init(nonce: String, dom: EngineDistilledDOM) {
        self.nonce = nonce
        self.dom = dom
    }

    /// Parses one report, or `nil` for anything that is not one of ours.
    ///
    /// Strict about the **frame** and about the **body**, unlike ``EnginePageTextReport/parse(_:)``,
    /// which is forgiving about the text: a frame with no nonce, or a body that is not the JSON we
    /// expect, is dropped rather than half-read. That strictness is the decision — a report nobody can
    /// parse already looks exactly like a page that never answered, and returning a partial structure
    /// would be worse, because a caller has no way to tell it from a short page.
    public static func parse(_ message: String) -> EngineDistilledDOMReport? {
        guard message.hasPrefix(sentinel) else { return nil }
        let body = message.dropFirst(sentinel.count)

        guard let colon = body.firstIndex(of: ":") else { return nil }
        let nonce = String(body[body.startIndex..<colon])
        guard !nonce.isEmpty else { return nil }

        let json = String(body[body.index(after: colon)...])
        guard let data = json.data(using: .utf8),
              let dom = try? JSONDecoder().decode(EngineDistilledDOM.self, from: data)
        else { return nil }
        return EngineDistilledDOMReport(nonce: nonce, dom: dom)
    }
}

/// A request from a page to open something new (`target=_blank`, `window.open`, ⌘-click).
public struct EngineNewTabRequest: Sendable, Equatable {
    public enum Disposition: String, Sendable, Codable {
        case foregroundTab
        case backgroundTab
        case newWindow
    }

    public var url: URL?
    public var disposition: Disposition
    public var isUserInitiated: Bool

    public init(url: URL?, disposition: Disposition, isUserInitiated: Bool = true) {
        self.url = url
        self.disposition = disposition
        self.isUserInitiated = isUserInitiated
    }
}

/// Engine → product callbacks.
///
/// Every requirement has a default, so a feature only implements what it cares about. The
/// defaults are chosen to be *safe*: unknown permissions prompt rather than silently grant.
@MainActor
public protocol EngineTabDelegate: AnyObject {
    func engineTab(_ tab: any EngineTab, didUpdate state: EngineNavigationState)
    func engineTab(_ tab: any EngineTab, didFail failure: EngineLoadFailure)
    func engineTabDidClose(_ tab: any EngineTab)
    func engineTab(_ tab: any EngineTab, didRequestNewTab request: EngineNewTabRequest) -> Bool
    func engineTab(_ tab: any EngineTab, decidePermission request: EnginePermissionRequest) -> EnginePermissionDecision
    /// Asked before a navigation starts — top-level **or** sub-frame.
    func engineTab(_ tab: any EngineTab, decideNavigation request: EngineNavigationRequest) -> EngineNavigationDecision
    /// Asked before anything is written to disk.
    func engineTab(_ tab: any EngineTab, decideDownload download: EngineDownload) -> EngineDownloadDecision
    /// Progress, completion and cancellation for a download already allowed.
    func engineTab(_ tab: any EngineTab, didUpdateDownload download: EngineDownload)
}

extension EngineTabDelegate {
    public func engineTab(_ tab: any EngineTab, didUpdate state: EngineNavigationState) {}
    public func engineTab(_ tab: any EngineTab, didFail failure: EngineLoadFailure) {}
    public func engineTabDidClose(_ tab: any EngineTab) {}

    /// Default: honour popups as new tabs. A browser that silently swallows `target=_blank`
    /// looks broken, and the window layer can still refuse.
    public func engineTab(_ tab: any EngineTab, didRequestNewTab request: EngineNewTabRequest) -> Bool { true }

    /// Default: never auto-grant. Fail safe.
    public func engineTab(_ tab: any EngineTab, decidePermission request: EnginePermissionRequest) -> EnginePermissionDecision { .prompt }

    /// Default: **allow**.
    ///
    /// Note this default is the *opposite* of `decideDownload`'s, deliberately. A forgotten
    /// download policy produces no file; a forgotten navigation policy that denied by default
    /// would produce a browser that loads nothing, which is a far worse failure. The risk this
    /// hook guards against — reaching a tracker — is smaller than the risk of the product
    /// looking broken, so blocking is opt-in from a list the person can see and edit.
    public func engineTab(_ tab: any EngineTab, decideNavigation request: EngineNavigationRequest) -> EngineNavigationDecision { .allow }

    /// Default: **deny**.
    ///
    /// CEF's own default here is `.allow(destination: nil)`, which writes into `~/Downloads`
    /// without anyone being asked. That is the wrong default for a browser — any page could
    /// fill the user's disk — and it is doubly wrong once an agent can drive navigation
    /// (`AGENT-SURFACE.md` §6 names downloads as a consent-required verb). Failing safe means a
    /// forgotten policy produces a download that does not happen, which is visible, rather than
    /// a file nobody asked for, which is not.
    public func engineTab(_ tab: any EngineTab, decideDownload download: EngineDownload) -> EngineDownloadDecision { .deny }

    public func engineTab(_ tab: any EngineTab, didUpdateDownload download: EngineDownload) {}
}
