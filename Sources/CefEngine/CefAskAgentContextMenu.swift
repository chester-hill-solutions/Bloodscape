import CefKit
import EngineBridge

/// Retains only the invocation actually offered by the native menu, until selection or dismissal.
struct CefAskAgentContextMenu {
    static let commandID = 26_501
    private var offeredRequest: EngineContextMenuRequest?

    static func request(from params: CefContextMenuParams) -> EngineContextMenuRequest {
        EngineContextMenuRequest(viewportPoint: .init(x: Double(params.x), y: Double(params.y)),
                                 linkURL: params.linkURL, selectionText: params.selectionText,
                                 isEditable: params.isEditable)
    }

    mutating func offer(_ request: EngineContextMenuRequest, allowed: Bool) -> Bool {
        let point = request.viewportPoint
        let canOffer = allowed && point.x.isFinite && point.y.isFinite && point.x >= 0 && point.y >= 0
        offeredRequest = canOffer ? request : nil
        return canOffer
    }

    mutating func takeRequest(commandID: Int, matching request: EngineContextMenuRequest) -> EngineContextMenuRequest? {
        guard commandID == Self.commandID else { return nil }
        defer { offeredRequest = nil }
        guard offeredRequest == request else { return nil }
        return offeredRequest
    }

    mutating func dismiss() { offeredRequest = nil }
}
