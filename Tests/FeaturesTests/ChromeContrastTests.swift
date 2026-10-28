import AppKit
import Testing
@testable import UI

@MainActor @Suite("Small browser instructions meet text contrast targets")
struct ChromeContrastTests {
    @Test("secondary text remains legible on light and dark chrome, cards and input surfaces")
    func secondaryTextContrast() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                // Opaque native surfaces and the supported material/card range inspected in QA.
                let whites: [CGFloat] = name == .aqua ? [1, 0.93, 0.90, 0.86] : [0.10, 0.20, 0.25, 0.30]
                let backgrounds = whites.map { NSColor(srgbRed: $0, green: $0, blue: $0, alpha: 1) }
                    + (name == .aqua ? [NSColor(srgbRed: 0.745, green: 0.804, blue: 0.902, alpha: 1)] : [])
                for background in backgrounds {
                    for text in [ChromeColors.secondaryTextColor, ChromeColors.errorTextColor] {
                        let ratio = contrast(text, background)
                        #expect(ratio >= 4.5, "\(name.rawValue), background \(background): \(ratio)")
                    }
                }
            }
        }
    }

    @Test("primary action tint supports a white text label")
    func primaryActionContrast() {
        #expect(contrast(NSColor(srgbRed: 0, green: 0.33, blue: 0.70, alpha: 1), .white) >= 4.5)
    }

    private func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        func luminance(_ c: NSColor) -> CGFloat {
            let rgb = c.usingColorSpace(.sRGB)!
            func linear(_ x: CGFloat) -> CGFloat { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
