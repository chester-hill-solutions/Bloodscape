import EngineBridge
import Foundation

@MainActor
public protocol AgentNativeControlling: AnyObject {
    func agentPageDialog(itemID: SidebarItemID) throws -> EnginePageDialogState
    func agentHandleDialog(itemID: SidebarItemID, dialogID: String, accept: Bool, promptText: String?) throws
    /// Every native surface this tab is waiting on: dialogs the agent can answer, and person-owned
    /// file/auth surfaces it can only cancel. An empty list means "measured, nothing pending".
    func agentNativeSurfaces(itemID: SidebarItemID) throws -> [EngineNativeSurface]
    /// Cancels a person-owned surface. A dialog is not cancellable this way; answer it with
    /// `agentHandleDialog` so its kind is respected. `false` means no such pending surface.
    func agentCancelNativeSurface(itemID: SidebarItemID, surfaceID: String) throws -> Bool
    func agentSelectOption(itemID: SidebarItemID, frameID: String?, request: EngineSelectOptionRequest,
                           timeout: Duration) async throws -> EngineSelectOptionReport
}

public extension AgentNativeControlling {
    func agentNativeSurfaces(itemID: SidebarItemID) throws -> [EngineNativeSurface] {
        throw AgentPageActionError.unsupported
    }
    func agentCancelNativeSurface(itemID: SidebarItemID, surfaceID: String) throws -> Bool { false }
}

public enum NativeControlError: Error, Sendable, Equatable, CustomStringConvertible {
    case dialogOpen(tabID: SidebarItemID, dialogID: String)
    case surfacePending(tabID: SidebarItemID, surfaceID: String, kind: EngineNativeSurface.Kind,
                        owner: EngineNativeSurface.Owner)
    case staleDialog(String)
    case staleSurface(String)
    case notCancellable(String)
    case invalidDialogResponse
    case picker(String)
    case selectionRefused(String)

    public var description: String {
        switch self {
        case .dialogOpen(let tab, let dialog):
            "Tab \(tab) is blocked by dialog \(dialog). Use get_dialog and handle_dialog. An interrupted action may already have changed the page; inspect it before retrying."
        case .surfacePending(let tab, let surface, let kind, let owner):
            owner == .person
                ? "Tab \(tab) is waiting for the person: \(kind.label) (surface \(surface)). The agent may cancel it with cancel_surface, but cannot answer it. Read get_surfaces again after the person responds."
                : "Tab \(tab) is blocked by \(kind.label) (surface \(surface)). Use get_dialog and handle_dialog."
        case .staleDialog(let id): "Dialog \(id) is no longer pending. Read get_dialog again; do not answer a replacement dialog with an old ID."
        case .staleSurface(let id): "Surface \(id) is no longer pending. Read get_surfaces again; do not cancel a replacement surface with an old ID."
        case .notCancellable(let id): "Surface \(id) belongs to the page. Answer it with handle_dialog; cancel_surface is only for the person-owned file and sign-in surfaces."
        case .invalidDialogResponse: "Prompt text is accepted only for an accepted prompt and must fit 4096 UTF-8 bytes."
        case .picker(let kind):
            kind == "select" ? "Use select_option by label or value for a native select. Pointer/key input would open an opaque native menu."
                : kind == "file" ? "This control opens a file chooser. The person must choose the file."
                : "This control opens a native \(kind) picker. Use set_field with the field's platform value."
        case .selectionRefused(let reason): "Selection refused: \(reason)."
        }
    }
}
