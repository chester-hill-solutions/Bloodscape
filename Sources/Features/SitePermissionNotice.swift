import BaseKit
import Foundation

public struct SitePermissionNotice: Identifiable, Sendable, Equatable {
    public var id: String
    public var itemID: SidebarItemID
    public var origin: String
    public var permission: String
    public var isPrivate: Bool

    public var displayPermission: String {
        switch permission {
        case "camera": "Video capture (camera or screen)"
        case "microphone": "Audio capture (microphone or system audio)"
        case "cameraAndMicrophone": "Video and audio capture (camera, screen, microphone or system audio)"
        default: permission
        }
    }
}
