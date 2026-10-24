import Foundation

/// A text selection a person made on a page, as the page reported it.
///
/// The text is page-authored and the box is where the page laid the selection out, so anything a
/// product builds from this is `pageContent` — the same rule every page read follows
/// (`AGENT-SURFACE.md` §11). This is a **person's** selection, not an agent action, but the
/// provenance of the *value* is the same: a page wrote it.
public struct EngineSelection: Sendable, Equatable, Decodable {
    /// The selected text, exactly as the page's own `toString()` produced it.
    public var text: String
    /// The selection's viewport rectangle, in the same space as `getBoundingClientRect` — which is
    /// where an overlay that points at the selection has to draw.
    public var box: EngineElementHandles.Box

    public init(text: String, box: EngineElementHandles.Box) {
        self.text = text
        self.box = box
    }
}

/// A page's report of its current selection, pushed over the console channel.
///
/// Unlike the five **reads**, this is unsolicited: nothing asked the page for it, so there is no nonce
/// and no waiter to resume. The sentinel is what makes the report ours; a body of `null` means the
/// selection was **cleared** (a click elsewhere, a scroll), which is a real answer rather than a
/// silent absence — without it an action bar would float over a selection that no longer exists.
public struct EngineSelectionReport: Sendable, Equatable {
    /// The marker the injected script prefixes its selection reports with. Distinct from the read
    /// sentinels and not a prefix of any of them, so it shares the one channel without confusion.
    public static let sentinel = "__crab_selection__"

    /// The selection, or `nil` when the page reported that there is none.
    public var selection: EngineSelection?

    public init(selection: EngineSelection?) {
        self.selection = selection
    }

    /// Parses one report, or `nil` for anything that is not ours.
    ///
    /// Strict about the frame, exactly as the read reports are: a frame we cannot parse is dropped,
    /// because a partial selection is worse than none — an action bar over the wrong text is a
    /// mistaken act by the person it is shown to.
    public static func parse(_ message: String) -> EngineSelectionReport? {
        guard message.hasPrefix(sentinel) else { return nil }
        let body = message.dropFirst(sentinel.count)
        if body == "null" { return EngineSelectionReport(selection: nil) }
        guard let data = body.data(using: .utf8),
              let selection = try? JSONDecoder().decode(EngineSelection.self, from: data)
        else { return nil }
        return EngineSelectionReport(selection: selection)
    }
}
