import Foundation

/// What the page reports beneath a person's viewport point, without clicking or scrolling.
/// A `passage` is plain page content; its presence does not imply an interactive control.
public struct EngineElementAtPoint: Sendable, Equatable, Decodable {
    public var handle: String
    public var role: String
    /// A whitespace-collapsed label or passage prefix, limited to 2,048 Unicode scalars.
    public var text: String
    public var box: EngineElementHandles.Box
    public var isEditable: Bool
    public var nativeControl: String?

    public init(handle: String, role: String, text: String,
                box: EngineElementHandles.Box, isEditable: Bool, nativeControl: String? = nil) {
        self.handle = handle
        self.role = role
        self.text = text
        self.box = box
        self.isEditable = isEditable
        self.nativeControl = nativeControl
    }
}

/// A nonce-framed point read. `element == nil` is an answered read with no visible hit;
/// a nil report from the engine means no answer was obtained.
public struct EngineElementAtPointReport: Sendable, Equatable {
    public static let sentinel = "__crab_element_at_point__"
    public var nonce: String
    public var element: EngineElementAtPoint?

    public init(nonce: String, element: EngineElementAtPoint?) {
        self.nonce = nonce
        self.element = element
    }

    public static func parse(_ message: String) -> Self? {
        guard let frame = EngineConsoleReport.parse(message, sentinel: sentinel) else { return nil }
        return decode(frame)
    }

    public static func decode(_ frame: EngineConsoleReport) -> Self? {
        struct Presence: Decodable { var found: Bool }
        guard frame.sentinel == sentinel, !frame.nonce.isEmpty, frame.body.utf8.count <= 32_768,
              let data = frame.body.data(using: .utf8),
              let presence = try? JSONDecoder().decode(Presence.self, from: data) else { return nil }
        guard presence.found else { return Self(nonce: frame.nonce, element: nil) }
        guard let element = try? JSONDecoder().decode(EngineElementAtPoint.self, from: data),
              element.handle.hasPrefix("eh_"), element.handle.utf8.count > 3, element.handle.utf8.count <= 256,
              ["button", "link", "textbox", "checkbox", "radio", "menuitem", "tab", "combobox",
               "switch", "option", "passage"].contains(element.role),
              element.text.unicodeScalars.count <= 2_048,
              element.box.x.isFinite, element.box.y.isFinite,
              element.box.width.isFinite, element.box.height.isFinite,
              element.box.width > 0, element.box.height > 0 else { return nil }
        return Self(nonce: frame.nonce, element: element)
    }
}
