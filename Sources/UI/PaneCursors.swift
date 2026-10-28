import AppKit

/// Cursors the pane workspace owns.
///
/// The split cursor is **drawn**, not shipped as an image. A cursor is 28 pt of geometry, and a raster
/// asset would need a resource bundle, two representations, and a hotspot that can drift from the
/// drawing — for a glyph two rounded rectangles and three dots can express exactly. It is the same
/// reason the agent pointer is an overlay rather than an OS cursor.
@MainActor
enum PaneCursors {
    /// Two panes either side of a draggable divider.
    ///
    /// Shown while a tab is dragged over a valid drop target, so the gesture says *"this will split"*
    /// before the drop. The plain closed hand said only "carrying something".
    static let split: NSCursor = makeSplit()

    private static func makeSplit() -> NSCursor {
        let size = NSSize(width: 28, height: 28)
        let image = NSImage(size: size, flipped: false) { _ in
            let panes = NSBezierPath()
            panes.appendRoundedRect(NSRect(x: 3.5, y: 5.5, width: 8, height: 17), xRadius: 2.5, yRadius: 2.5)
            panes.appendRoundedRect(NSRect(x: 16.5, y: 5.5, width: 8, height: 17), xRadius: 2.5, yRadius: 2.5)

            // White halo first: a cursor crosses pages of every colour, and a thin black line on a
            // dark page is invisible. The halo is the same reason native cursors carry one.
            NSColor.white.setStroke()
            panes.lineWidth = 4
            panes.stroke()
            NSColor.black.setStroke()
            panes.lineWidth = 1.6
            panes.stroke()

            let dots = NSBezierPath()
            let halo = NSBezierPath()
            for y in [8.0, 13.0, 18.0] {
                dots.appendOval(in: NSRect(x: 12.6, y: y, width: 2.8, height: 2.8))
                halo.appendOval(in: NSRect(x: 11.8, y: y - 0.8, width: 4.4, height: 4.4))
            }
            NSColor.white.setFill()
            halo.fill()
            NSColor.black.setFill()
            dots.fill()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 14, y: 14))
    }
}
