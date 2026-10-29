import Foundation

/// One frame's offset in its parent document, reported by the parent.
///
/// The parent document is the only place that can measure its own iframe element, and it can do so
/// even when the child is cross-origin: the iframe element belongs to the parent. Walking the parent
/// chain therefore yields a top-viewport point for any frame CEF exposes, without reading the child's
/// DOM from the top document.
public struct EngineFrameOffsetReport: Codable, Sendable, Equatable {
    public static let sentinel = "__crab_frame_offset__"

    public var nonce: String
    public var found: Bool
    public var x: Double
    public var y: Double

    public init(nonce: String, found: Bool, x: Double = 0, y: Double = 0) {
        self.nonce = nonce
        self.found = found
        self.x = x
        self.y = y
    }

    public static func decode(_ frame: EngineConsoleReport) -> EngineFrameOffsetReport? {
        try? JSONDecoder().decode(EngineFrameOffsetReport.self, from: Data(frame.body.utf8))
    }
}
