import Foundation

/// One framed report a page sent back over the console channel.
///
/// The frame is the part every JSON-bodied read agrees on: a **sentinel** that marks a report as ours
/// out of the page's ordinary console traffic, a **nonce** that ties it to the read in flight, and then
/// the **body** — the page's JSON, verbatim. The distilled-DOM read and the element-handles read carry
/// different bodies but the same frame, so the frame is its own type and each report is this frame plus
/// the decode it applies to ``body``.
///
/// This is a DRY decision rather than a preference, and the failure it avoids is silent: the split
/// between the script that *writes* the string and the code that *reads* it is the part most likely to
/// break, and a mismatch looks exactly like a page that never answered, with every symptom pointing at
/// the page. One implementation of the split is one place to get it right.
///
/// The split is **bounded, not greedy**: only the first colon after the nonce separates it from the
/// body, because the body is free-form JSON and may contain colons, braces and the sentinel itself.
public struct EngineConsoleReport: Sendable, Equatable {
    /// The marker that picks a report out of the page's own console traffic. It is the sentinel of the
    /// report type that wrote the frame, and it is carried rather than implied so a routed dispatch can
    /// decide *which* read a message belongs to without re-checking every prefix itself.
    public var sentinel: String
    /// The nonce the read minted, so a report can be matched to the read that asked for it. A stale
    /// report, or one a page invented, carries the wrong nonce and is dropped.
    public var nonce: String
    /// The body, **verbatim**: everything after the first colon. Its meaning is the report type's, not
    /// the frame's, which is the separation that lets two reads share this one implementation.
    public var body: String

    public init(sentinel: String, nonce: String, body: String) {
        self.sentinel = sentinel
        self.nonce = nonce
        self.body = body
    }

    /// Splits one console message into a frame for `sentinel`, or `nil` for anything that is not one.
    ///
    /// Strict about the frame and nothing else: a missing sentinel, a missing nonce, or a missing
    /// separator means the message is not ours — and nothing here judges the body, because a body the
    /// report cannot decode is that report's failure, never a partially-read frame.
    public static func parse(_ message: String, sentinel: String) -> EngineConsoleReport? {
        guard message.hasPrefix(sentinel) else { return nil }
        let rest = message.dropFirst(sentinel.count)

        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let nonce = String(rest[rest.startIndex..<colon])
        guard !nonce.isEmpty else { return nil }

        return EngineConsoleReport(
            sentinel: sentinel,
            nonce: nonce,
            body: String(rest[rest.index(after: colon)...])
        )
    }

    /// Splits one console message against a set of sentinels, returning the frame of whichever matched.
    ///
    /// The console dispatch is the one place that has to know the whole set, and routing *by sentinel*
    /// is what keeps a fourth read from becoming a fourth prose-shaped prefix check. The sentinels are
    /// distinct and none is a prefix of another, so the order they are offered in is not load-bearing.
    public static func parse(_ message: String, sentinels: [String]) -> EngineConsoleReport? {
        guard let sentinel = sentinels.first(where: { message.hasPrefix($0) }) else { return nil }
        return parse(message, sentinel: sentinel)
    }
}
