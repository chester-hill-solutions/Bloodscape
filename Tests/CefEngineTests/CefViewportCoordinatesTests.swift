import EngineBridge
import Foundation
import Testing

@testable import CefEngine

@Suite("CEF geometry and native input share zoomed view coordinates")
struct CefViewportCoordinatesTests {
    private let css = EngineElementHandles.Box(x: 300, y: 150, width: 120, height: 30)

    private func close(_ left: Double, _ right: Double) -> Bool { abs(left - right) < 0.000_001 }

    @Test("default, positive and negative zoom use Chromium's rendering multiplier")
    func zoomLevelFactor() throws {
        let standard = try #require(CefViewportCoordinates(zoomLevel: 0))
        let larger = try #require(CefViewportCoordinates(zoomLevel: 2))
        let smaller = try #require(CefViewportCoordinates(zoomLevel: -2))
        #expect(standard.nativeBox(fromCSS: css) == css)
        #expect(close(larger.scale, 1.44))
        #expect(close(smaller.scale, 1 / 1.44))
        let enlarged = larger.nativeBox(fromCSS: css), reduced = smaller.nativeBox(fromCSS: css)
        #expect(close(enlarged.x, 432) && close(enlarged.y, 216))
        #expect(close(enlarged.width, 172.8) && close(enlarged.height, 43.2))
        #expect(close(reduced.x, 300 / 1.44) && close(reduced.width, 120 / 1.44))
    }

    @Test("all renderer report families return the same native rectangle without altering evidence")
    func reportFamiliesNormalizeTogether() throws {
        let coordinates = try #require(CefViewportCoordinates(zoomLevel: 2))
        let expected = coordinates.nativeBox(fromCSS: css)
        let selection = coordinates.native(EngineSelectionReport(selection: .init(text: "Selected 🦀", box: css)))
        let handles = coordinates.native(EngineElementHandlesReport(nonce: "handles", handles: .init(
            elements: [.init(handle: "eh_doc_1", role: "textbox", text: "Field", box: css)], isTruncated: true)))
        let box = coordinates.native(EngineElementBoxReport(nonce: "box", slot: .init(found: true, role: "textbox",
            box: css, isVisible: true, isEnabled: false, isEditable: true, receivesEvents: false, isStable: false)))
        let selector = coordinates.native(EngineSelectorMatchReport(nonce: "selector", match: .init(
            matched: true, found: true, handle: "eh_doc_1", role: "textbox", box: css)))
        let hit = coordinates.native(EngineElementAtPointReport(nonce: "point", element: .init(
            handle: "eh_doc_1", role: "textbox", text: "Field", box: css, isEditable: true)))

        #expect(selection.selection?.box == expected && selection.selection?.text == "Selected 🦀")
        #expect(handles.handles.elements.first?.box == expected && handles.handles.isTruncated)
        #expect(box.slot.box == expected && box.nonce == "box")
        #expect(!box.slot.isEnabled && !box.slot.receivesEvents && !box.slot.isStable && box.slot.isEditable)
        #expect(selector.match.box == expected && selector.match.handle == "eh_doc_1")
        #expect(hit.element?.box == expected && hit.element?.text == "Field" && hit.element?.isEditable == true)
        #expect(handles.nonce == "handles" && selector.nonce == "selector" && hit.nonce == "point")
    }

    @Test("a reported native box center converts back to the CSS hit-test point at every zoom")
    func nativeClickAndContextMenuHitTestRoundTrip() throws {
        for level in [-2.0, 0.0, 2.0] {
            let coordinates = try #require(CefViewportCoordinates(zoomLevel: level))
            let native = coordinates.nativeBox(fromCSS: css)
            let center = EnginePoint(x: native.x + native.width / 2, y: native.y + native.height / 2)
            let hitPoint = coordinates.cssPoint(fromNative: center)
            #expect(close(hitPoint.x, 360) && close(hitPoint.y, 165))
            let back = coordinates.nativePoint(fromCSS: hitPoint)
            #expect(close(back.x, center.x) && close(back.y, center.y))
        }
    }

    @Test("cleared selections and answered absent geometry stay absent")
    func absenceIsNotInventedGeometry() throws {
        let coordinates = try #require(CefViewportCoordinates(zoomLevel: 2))
        #expect(coordinates.native(EngineSelectionReport(selection: nil)).selection == nil)
        #expect(coordinates.native(EngineElementBoxReport(nonce: "missing", slot: .init(found: false))).slot.box == nil)
        #expect(coordinates.native(EngineSelectorMatchReport(nonce: "missing", match: .init())).match.box == nil)
        #expect(coordinates.native(EngineElementAtPointReport(nonce: "missing", element: nil)).element == nil)
        let handles = coordinates.native(EngineElementHandlesReport(nonce: "missing", handles: .init(
            elements: [.init(handle: "eh_doc_1", role: "button", text: "No rectangle", box: nil)], isTruncated: false)))
        #expect(handles.handles.elements.first?.box == nil)
    }

    @Test("selection geometry round-trips without clamping offscreen origins or changing its text")
    func selectionBoxRoundTrip() throws {
        let coordinates = try #require(CefViewportCoordinates(zoomLevel: -2))
        let original = EngineSelection(text: "café 🦀 中文", box: .init(x: -12, y: -5, width: 800, height: 20))
        let selection = try #require(coordinates.native(.init(selection: original)).selection)
        let origin = coordinates.cssPoint(fromNative: .init(x: selection.box.x, y: selection.box.y))
        let extent = coordinates.cssPoint(fromNative: .init(x: selection.box.width, y: selection.box.height))
        #expect(selection.text == original.text)
        #expect(close(origin.x, -12) && close(origin.y, -5))
        #expect(close(extent.x, 800) && close(extent.y, 20))
    }

    @Test("nonfinite or unrepresentable zoom cannot invent a usable coordinate scale")
    func invalidZoomIsRefused() {
        for level in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude, -.greatestFiniteMagnitude] {
            #expect(CefViewportCoordinates(zoomLevel: level) == nil)
        }
    }

    /// The viewport a report carries must cross the bridge in the **same** space as the boxes it
    /// explains. A CSS-pixel viewport beside point-space boxes would describe a rect the page does not
    /// have — on a zoomed-in page it would be smaller than the boxes it contains, and every element
    /// would read clipped against it. The flags themselves are booleans decided in the page and are not
    /// touched by the conversion, which is the point of deciding them there.
    @Test("a reported viewport is converted by the same multiplier as the boxes, and the flags are not touched")
    func viewportTakesTheSameConversionAsTheBoxes() throws {
        let coordinates = try #require(CefViewportCoordinates(zoomLevel: 2))
        let report = EngineElementHandlesReport(nonce: "handles", handles: .init(
            elements: [.init(handle: "eh_doc_1", role: "button", text: "Go", box: css,
                             inViewport: false, isClipped: true)],
            isTruncated: false,
            viewport: EngineViewport(width: 1000, height: 700)
        ))

        let native = coordinates.native(report)
        let expected = coordinates.nativeBox(fromCSS: css)
        #expect(close(native.handles.viewport?.width ?? 0, 1440))
        #expect(close(native.handles.viewport?.height ?? 0, 1008))
        #expect(native.handles.elements.first?.box == expected)
        #expect(native.handles.elements.first?.inViewport == false, "a space-free boolean is not rescaled")
        #expect(native.handles.elements.first?.isClipped == true)

        // And absence stays absent: a report with no viewport must not gain a 0×0 one.
        #expect(coordinates.native(EngineElementHandlesReport(nonce: "n", handles: .init(
            elements: [], isTruncated: false))).handles.viewport == nil)
    }
}
