import Foundation

/// A person's page context-menu invocation. Strings and URLs remain untrusted page content.
/// The viewport uses content-view points with a top-left origin, matching EngineTab geometry reports.
public struct EngineContextMenuRequest: Sendable, Equatable {
    public var viewportPoint: EnginePoint
    public var linkURL: URL?
    public var selectionText: String
    public var isEditable: Bool

    public init(viewportPoint: EnginePoint, linkURL: URL? = nil,
                selectionText: String = "", isEditable: Bool = false) {
        self.viewportPoint = viewportPoint
        self.linkURL = linkURL
        self.selectionText = selectionText
        self.isEditable = isEditable
    }
}
