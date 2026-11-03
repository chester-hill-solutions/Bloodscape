import EngineBridge
import Foundation

/// Renderer scripts measure CSS pixels; CEF mouse input and browser overlays use view points.
/// Chromium's ZoomLevelToZoomFactor is pow(1.2, level), independent of device/backing scale:
/// https://chromium.googlesource.com/chromium/src/+/main/third_party/blink/common/page/page_zoom.cc
struct CefViewportCoordinates {
    let scale: Double

    init?(zoomLevel: Double) {
        let scale = pow(1.2, zoomLevel)
        guard zoomLevel.isFinite, scale.isFinite, scale > 0 else { return nil }
        self.scale = scale
    }

    func nativePoint(fromCSS point: EnginePoint) -> EnginePoint {
        .init(x: point.x * scale, y: point.y * scale)
    }

    func cssPoint(fromNative point: EnginePoint) -> EnginePoint {
        .init(x: point.x / scale, y: point.y / scale)
    }

    func nativeBox(fromCSS box: EngineElementHandles.Box) -> EngineElementHandles.Box {
        .init(x: box.x * scale, y: box.y * scale, width: box.width * scale, height: box.height * scale)
    }

    /// A viewport measured in CSS pixels, in content-view points.
    ///
    /// The same multiplier the boxes take, and it has to be: a report whose boxes are points and whose
    /// viewport is CSS pixels would describe a viewport larger than the boxes it contains, so every
    /// element on a zoomed-in page would read clipped against a rect that does not exist. The booleans
    /// computed in the page are already space-free and are not touched here.
    func nativeViewport(fromCSS viewport: EngineViewport) -> EngineViewport {
        .init(width: viewport.width * scale, height: viewport.height * scale)
    }

    func native(_ report: EngineSelectionReport) -> EngineSelectionReport {
        var result = report
        result.selection = report.selection.map { selection in
            var result = selection
            result.box = nativeBox(fromCSS: selection.box)
            return result
        }
        return result
    }

    func native(_ report: EngineElementHandlesReport) -> EngineElementHandlesReport {
        var result = report
        result.handles.elements = report.handles.elements.map { element in
            var result = element
            result.box = element.box.map { nativeBox(fromCSS: $0) }
            return result
        }
        // The viewport takes the same conversion as the boxes in the same report — never one without
        // the other. `inViewport`/`isClipped` were decided in the page, in CSS space, and are booleans:
        // they cross unconverted, which is the whole reason the comparison lives there.
        result.handles.viewport = report.handles.viewport.map { nativeViewport(fromCSS: $0) }
        return result
    }

    func native(_ report: EngineElementBoxReport) -> EngineElementBoxReport {
        var result = report
        result.slot.box = report.slot.box.map { nativeBox(fromCSS: $0) }
        return result
    }

    func native(_ report: EngineSelectorMatchReport) -> EngineSelectorMatchReport {
        var result = report
        result.match.box = report.match.box.map { nativeBox(fromCSS: $0) }
        return result
    }

    func native(_ report: EngineElementAtPointReport) -> EngineElementAtPointReport {
        var result = report
        result.element = report.element.map { element in
            var result = element
            result.box = nativeBox(fromCSS: element.box)
            return result
        }
        return result
    }
}
