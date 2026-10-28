import AppKit
import SwiftUI

/// Secondary instructions remain readable on the browser's light/dark chrome and cards.
/// Native faint label colours are suitable for decoration, but not essential small text.
public enum ChromeColors {
    public static var secondaryText: Color { Color(nsColor: secondaryTextColor) }
    public static var action: Color { Color(red: 0, green: 0.33, blue: 0.70) }
    public static var errorText: Color { Color(nsColor: errorTextColor) }

    public static var errorTextColor: NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 1, green: 0.72, blue: 0.74, alpha: 1)
                : NSColor(srgbRed: 0.65, green: 0, blue: 0.10, alpha: 1)
        }
    }

    public static var secondaryTextColor: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(srgbRed: dark ? 0.78 : 0.30, green: dark ? 0.78 : 0.30,
                           blue: dark ? 0.78 : 0.30, alpha: 1)
        }
    }
}
