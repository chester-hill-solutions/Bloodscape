import BaseKit
import EngineBridge
import Foundation

/// A person-owned native surface, flattened for the cooperation panel.
///
/// The engine reports surfaces per tab; the panel needs a row that can name the tab, show the
/// surface and offer the two person actions (reveal the tab, cancel the surface). Dialog content is
/// page-authored and is only displayed as text; nothing here grants authority.
public struct NativeSurfaceNotice: Identifiable, Sendable, Equatable {
    public var id: String { surface.id }
    public var itemID: SidebarItemID
    public var title: String
    public var surface: EngineNativeSurface

    public init(itemID: SidebarItemID, title: String, surface: EngineNativeSurface) {
        self.itemID = itemID
        self.title = title
        self.surface = surface
    }

    /// What the person is being asked to do, without repeating page text.
    public var action: String {
        switch surface.kind {
        case .fileChooser: "Choose a file"
        case .httpAuth: "Sign in"
        case .permission: "Decide a permission"
        default: surface.kind.label
        }
    }
}
