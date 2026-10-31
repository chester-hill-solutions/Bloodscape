import Foundation

/// Browser-owned identity around page-authored dialog content. No text here grants authority.
public struct EnginePageDialog: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case alert, confirm, prompt, beforeUnload = "before_unload" }
    public let id: String
    public let kind: Kind
    public let message: String
    public let origin: String
    public let defaultPromptText: String
    public let isReload: Bool
    public let isTruncated: Bool

    public init(id: String = "dlg_" + UUID().uuidString, kind: Kind, message: String,
                origin: String = "", defaultPromptText: String = "", isReload: Bool = false) {
        self.id = id; self.kind = kind
        self.message = String(message.unicodeScalars.prefix(2_048))
        self.origin = String(origin.unicodeScalars.prefix(512))
        self.defaultPromptText = String(defaultPromptText.unicodeScalars.prefix(1_024))
        self.isReload = isReload
        self.isTruncated = message.unicodeScalars.count > 2_048 || origin.unicodeScalars.count > 512
            || defaultPromptText.unicodeScalars.count > 1_024
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, message, origin
        case defaultPromptText = "default_prompt_text", isReload = "is_reload", isTruncated = "is_truncated"
    }
}

public struct EnginePageDialogState: Sendable, Equatable {
    public var dialog: EnginePageDialog?
    public init(dialog: EnginePageDialog?) { self.dialog = dialog }
}
