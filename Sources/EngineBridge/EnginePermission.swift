import Foundation

/// Permissions a page can request, in engine-neutral terms.
///
/// Deliberately a small closed set. The engine's full permission surface is wider, but an
/// agent-facing broker should only ever expose decisions it can explain to a human
/// (`AGENT-SURFACE.md` §6), so unmapped requests collapse to `.other` and default to deny.
public enum EnginePermission: String, Sendable, CaseIterable, Codable {
    case camera
    case microphone
    case cameraAndMicrophone
    case geolocation
    case notifications
    case clipboardRead
    case other
}

public enum EnginePermissionDecision: Sendable, Equatable {
    case grant
    case deny
    /// Hand the decision to the user. Used by the default policy for anything impactful.
    case prompt
}

public struct EnginePermissionRequest: Sendable, Equatable {
    public var permission: EnginePermission
    public var requestingOrigin: URL?

    public init(permission: EnginePermission, requestingOrigin: URL?) {
        self.permission = permission
        self.requestingOrigin = requestingOrigin
    }
}
