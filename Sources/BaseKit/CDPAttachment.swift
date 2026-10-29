import Foundation
import TCPProbe

/// What the browser can honestly say about a DevTools (CDP) client driving it.
///
/// The agent surface is the **mediated** path: every call is authorized, audited and shown in the
/// agent bar. CDP is the **unmediated** path: a local process can attach to the published port and
/// drive the same pages with no cursor, no audit entry and no approval prompt. The browser cannot
/// make that path mediated, so it must at least say when it is open.
///
/// Detection is measured from the kernel's TCP table, not inferred. The app's own screenshots use
/// CEF's in-process DevTools dispatcher, which opens no TCP connection, so an established socket to
/// the CDP port is an external client. If the table cannot be read, the answer is `unavailable` —
/// never a false "none attached".
public struct CDPAttachmentSnapshot: Sendable, Equatable {

    public enum Detection: String, Sendable, Equatable {
        /// The TCP table was read. `attachedClients` is a real count (possibly zero).
        case available
        /// The table could not be read. `attachedClients` is `nil`; the UI must not claim zero.
        case unavailable
    }

    public var enabled: Bool
    public var address: String
    public var port: Int
    public var attachedClients: Int?
    public var detection: Detection

    public init(
        enabled: Bool,
        address: String = "",
        port: Int = 0,
        attachedClients: Int? = 0,
        detection: Detection = .available
    ) {
        self.enabled = enabled
        self.address = address
        self.port = port
        self.attachedClients = attachedClients
        self.detection = detection
    }

    public static let off = CDPAttachmentSnapshot(enabled: false)

    /// Reads the kernel's established sockets for the published CDP port.
    public static func measure(enabled: Bool, address: String, port: Int) -> CDPAttachmentSnapshot {
        guard enabled, port > 0, port <= Int(UInt16.max) else {
            return CDPAttachmentSnapshot(
                enabled: enabled, address: address, port: port,
                attachedClients: enabled ? nil : 0,
                detection: enabled ? .unavailable : .available
            )
        }
        let count = Int(crab_cdp_attached_clients(UInt16(port)))
        guard count >= 0 else {
            return CDPAttachmentSnapshot(
                enabled: true, address: address, port: port,
                attachedClients: nil, detection: .unavailable
            )
        }
        return CDPAttachmentSnapshot(
            enabled: true, address: address, port: port,
            attachedClients: count, detection: .available
        )
    }

    /// The four states the person and the agent must be able to tell apart.
    public func fallbackState(mcpSessionCount: Int) -> CDPFallbackState {
        guard enabled else { return .off }
        guard detection == .available, let attachedClients else { return .detectionUnavailable }
        if attachedClients > 0 {
            return mcpSessionCount > 0 ? .onClientWithMCP : .onClient
        }
        return .onNoClient
    }

    /// The person-facing warning, or `nil` when CDP is off. Deliberately not dismissible: a warning
    /// that can be hidden is a warning that will be hidden while the port is still open.
    public func warning(mcpSessionCount: Int) -> String? {
        switch fallbackState(mcpSessionCount: mcpSessionCount) {
        case .off:
            return nil
        case .onNoClient, .detectionUnavailable:
            return "DevTools access is on. A local process can drive this browser outside the agent surface; those actions are not shown here and are not audited."
        case .onClient:
            return "A DevTools client is driving this browser outside the agent surface. Its actions are not shown here and are not audited."
        case .onClientWithMCP:
            return "An additional DevTools client is attached. Its actions are outside the audit log."
        }
    }

    /// The agent-facing object carried by `capabilities`. `audited` is false whenever CDP is on,
    /// because the browser cannot audit what it does not mediate.
    public var unmediatedDevtools: UnmediatedDevtools {
        UnmediatedDevtools(
            enabled: enabled,
            attachedClients: enabled ? attachedClients : 0,
            detection: enabled ? detection.rawValue : Detection.available.rawValue,
            audited: !enabled
        )
    }

    public struct UnmediatedDevtools: Codable, Sendable, Equatable {
        public var enabled: Bool
        public var attachedClients: Int?
        public var detection: String
        public var audited: Bool

        public init(enabled: Bool, attachedClients: Int?, detection: String, audited: Bool) {
            self.enabled = enabled
            self.attachedClients = attachedClients
            self.detection = detection
            self.audited = audited
        }

        enum CodingKeys: String, CodingKey {
            case enabled
            case attachedClients = "attached_clients"
            case detection
            case audited
        }
    }
}

public enum CDPFallbackState: String, Sendable, Equatable {
    case off
    case onNoClient = "on_no_client"
    case onClient = "on_client"
    case onClientWithMCP = "on_client_with_mcp"
    case detectionUnavailable = "detection_unavailable"
}
