import EngineBridge
import Foundation

@MainActor
public protocol AgentNativeControlling: AnyObject {
    func agentPageDialog(itemID: SidebarItemID) throws -> EnginePageDialogState
    func agentHandleDialog(itemID: SidebarItemID, dialogID: String, accept: Bool, promptText: String?) throws
    func agentSelectOption(itemID: SidebarItemID, frameID: String?, request: EngineSelectOptionRequest,
                           timeout: Duration) async throws -> EngineSelectOptionReport
}

public enum NativeControlError: Error, Sendable, Equatable, CustomStringConvertible {
    case dialogOpen(tabID: SidebarItemID, dialogID: String)
    case staleDialog(String)
    case invalidDialogResponse
    case picker(String)
    case selectionRefused(String)

    public var description: String {
        switch self {
        case .dialogOpen(let tab, let dialog):
            "Tab \(tab) is blocked by dialog \(dialog). Use get_dialog and handle_dialog. An interrupted action may already have changed the page; inspect it before retrying."
        case .staleDialog(let id): "Dialog \(id) is no longer pending. Read get_dialog again; do not answer a replacement dialog with an old ID."
        case .invalidDialogResponse: "Prompt text is accepted only for an accepted prompt and must fit 4096 UTF-8 bytes."
        case .picker(let kind):
            kind == "select" ? "Use select_option by label or value for a native select. Pointer/key input would open an opaque native menu."
                : kind == "file" ? "This control opens a file chooser. The person must choose the file."
                : "This control opens a native \(kind) picker. Use set_field with the field's platform value."
        case .selectionRefused(let reason): "Selection refused: \(reason)."
        }
    }
}
