import Foundation

/// One browser-native surface that is waiting on somebody.
///
/// A page can stop what it is doing at several points that are not page content: a JavaScript
/// alert, a `beforeunload` warning, a file chooser, an HTTP authentication challenge, a permission
/// request. Each of those used to have its own ad-hoc path — or no path at all — which meant an
/// agent could be left calling a tab that was visibly wedged while the browser waited for a person.
///
/// This is the one shape every such surface is reported in, so `get_surfaces` can answer "what is
/// this tab waiting for?" without the caller knowing which subsystem raised it. The content rules
/// stay per-kind: a dialog message is page-authored, while an authentication realm is server text
/// and a file picker's detail is browser-owned.
///
/// `owner` is the safety boundary, not a hint:
/// - `.agent` — the page's own dialog, answerable with `handle_dialog` under tab authority.
/// - `.person` — a file chooser or credential prompt. The agent may **cancel** it, never answer it;
///   a path or password never enters the agent wire.
public struct EngineNativeSurface: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case alert
        case confirm
        case prompt
        case beforeUnload = "before_unload"
        case fileChooser = "file_chooser"
        case httpAuth = "http_auth"
        case permission

        /// The JavaScript dialog kinds are the ones `get_dialog`/`handle_dialog` own.
        public var isDialog: Bool {
            switch self {
            case .alert, .confirm, .prompt, .beforeUnload: true
            case .fileChooser, .httpAuth, .permission: false
            }
        }

        /// What a person would call this surface.
        public var label: String {
            switch self {
            case .alert: "Alert"
            case .confirm: "Confirmation"
            case .prompt: "Prompt"
            case .beforeUnload: "Leave page?"
            case .fileChooser: "Choose a file"
            case .httpAuth: "Sign in to this site"
            case .permission: "Permission request"
            }
        }
    }

    public enum Owner: String, Codable, Sendable {
        /// The agent may answer this surface (`handle_dialog`).
        case agent
        /// A person must answer this surface; the agent may only cancel it.
        case person
    }

    /// Opaque, stable while the surface is pending. Dialogs keep their `dlg_…` id so
    /// `handle_dialog` and `get_surfaces` name the same thing; person-owned surfaces use `ns_…`.
    public let id: String
    public let kind: Kind
    public let owner: Owner
    /// Origin the surface belongs to. Empty when the engine could not measure one.
    public let origin: String
    /// Bounded, human-readable detail: a dialog message, a realm, a picker's title. Never a
    /// credential or a chosen path.
    public let detail: String
    /// Whether page work must wait. A dialog, a credential prompt and a file chooser stop the page;
    /// a permission notice does not (the site retries after the person decides).
    public let isBlocking: Bool
    public let isTruncated: Bool

    public init(
        id: String,
        kind: Kind,
        owner: Owner,
        origin: String = "",
        detail: String = "",
        isBlocking: Bool,
        isTruncated: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.owner = owner
        self.origin = origin
        self.detail = detail
        self.isBlocking = isBlocking
        self.isTruncated = isTruncated
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, owner, origin, detail
        case isBlocking = "is_blocking"
        case isTruncated = "is_truncated"
    }
}

public extension EngineNativeSurface {
    /// The `kind` a page dialog maps to, so the dialog and surface vocabularies cannot drift.
    init(_ dialog: EnginePageDialog) {
        let kind: Kind = switch dialog.kind {
        case .alert: .alert
        case .confirm: .confirm
        case .prompt: .prompt
        case .beforeUnload: .beforeUnload
        }
        self.init(
            id: dialog.id,
            kind: kind,
            owner: .agent,
            origin: dialog.origin,
            detail: dialog.message,
            isBlocking: true,
            isTruncated: dialog.isTruncated
        )
    }
}
