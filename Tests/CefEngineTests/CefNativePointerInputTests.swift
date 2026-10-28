import CCef
import EngineBridge
import Foundation
import Testing

@testable import CefEngine

@MainActor
private final class PointerParameterProbe {
    var strings: [String: String] = [:]
    var numbers: [String: Double] = [:]
    var integers: [String: Int32] = [:]
    var method = ""
    var accept = true
    var rejectParameter = false
    var sawTransferredReference = false
    var retainedFactoryReference = false
    var destroyed = false
}

private let destroyPointerParameterProbe: @convention(c) (UnsafeMutableRawPointer?) -> Void = { opaque in
    guard let opaque else { return }
    let probe = Unmanaged<PointerParameterProbe>.fromOpaque(opaque).takeRetainedValue()
    MainActor.assumeIsolated { probe.destroyed = true }
}

@MainActor
@Suite("Fixed in-process pointer input retains scope and C API ownership")
struct CefNativePointerInputTests {
    @Test("a click sends movement, bounded left press and release with the correct button masks")
    func pointerSequence() throws {
        for count in [1, 2] {
            let events = try #require(CefNativePointerInput.events(atCSS: .init(x: 306.8, y: 220.75), clickCount: count))
            #expect(events.map(\.phase) == [.moved, .pressed, .released])
            #expect(events.map(\.button) == ["none", "left", "left"])
            #expect(events.map(\.buttons) == [0, 1, 0])
            #expect(events.map(\.clickCount) == [0, count, count])
            #expect(events.allSatisfy { $0.point == .init(x: 306.8, y: 220.75) })
        }
    }

    @Test("invalid coordinates and click counts are rejected before any browser lookup")
    func invalidInputDoesNotReachCEF() {
        for point in [EnginePoint(x: .nan, y: 0), .init(x: 0, y: .infinity), .init(x: -1, y: 2),
                      .init(x: 1_000_001, y: 0)] {
            #expect(CefNativePointerInput.events(atCSS: point, clickCount: 1) == nil)
            #expect(!CefNativePointerInput.click(atCSS: point, clickCount: 1, browserID: -1))
        }
        for count in [0, 3, Int.max] {
            #expect(CefNativePointerInput.events(atCSS: .init(x: 0, y: 0), clickCount: count) == nil)
        }
        #expect(!CefNativePointerInput.click(atCSS: .init(x: 0, y: 0), clickCount: 1, browserID: -1))
    }

    @Test("zoomed view coordinates become CSS parameters without a Retina multiplier")
    func viewportCoordinatesReachPointerParameters() throws {
        let coordinates = try #require(CefViewportCoordinates(zoomLevel: 2))
        let native = coordinates.nativePoint(fromCSS: .init(x: 300, y: 210))
        let css = coordinates.cssPoint(fromNative: native)
        let events = try #require(CefNativePointerInput.events(atCSS: css, clickCount: 1))
        #expect(abs(events[1].point.x - 300) < 0.000_001)
        #expect(abs(events[1].point.y - 210) < 0.000_001)
    }

    @Test("accepted and rejected execution preserve fixed UTF-16 parameters and balanced references")
    func parametersAndOwnership() throws {
        for accepted in [true, false] {
            let (result, probe) = try dispatchProbe(accepted: accepted)
            #expect(result == accepted)
            #expect(probe.method == "Input.dispatchMouseEvent")
            #expect(probe.strings == ["type": "mousePressed", "button": "left", "pointerType": "mouse"])
            #expect(probe.numbers == ["x": 306.8, "y": 220.75])
            #expect(probe.integers == ["buttons": 1, "clickCount": 2])
            #expect(probe.sawTransferredReference && probe.retainedFactoryReference && probe.destroyed)
        }
    }

    @Test("parameter rejection releases only the caller's reference and never executes a command")
    func rejectedParametersDoNotLeak() throws {
        let (result, probe) = try dispatchProbe(accepted: true, rejectParameter: true)
        #expect(!result && probe.method.isEmpty)
        #expect(!probe.sawTransferredReference && probe.retainedFactoryReference && probe.destroyed)
    }

    private static func text(_ value: UnsafePointer<cef_string_t>?) -> String {
        guard let value, let characters = value.pointee.str else { return "" }
        return String(decoding: UnsafeBufferPointer(start: characters, count: value.pointee.length), as: UTF16.self)
    }

    private static func owner(_ value: UnsafeMutablePointer<cef_dictionary_value_t>) -> PointerParameterProbe {
        let opaque = ccef_object_get_swift(UnsafeMutableRawPointer(value))!
        return Unmanaged<PointerParameterProbe>.fromOpaque(opaque).takeUnretainedValue()
    }

    private func dispatchProbe(accepted: Bool, rejectParameter: Bool = false) throws -> (Bool, PointerParameterProbe) {
        let probe = PointerParameterProbe()
        probe.accept = accepted
        probe.rejectParameter = rejectParameter
        let opaque = Unmanaged.passRetained(probe).toOpaque()
        let allocation = ccef_object_alloc(MemoryLayout<cef_dictionary_value_t>.stride, opaque, destroyPointerParameterProbe)
        if allocation == nil { Unmanaged<PointerParameterProbe>.fromOpaque(opaque).release() }
        let parameters = try #require(allocation).assumingMemoryBound(to: cef_dictionary_value_t.self)
        let base = UnsafeMutableRawPointer(parameters).assumingMemoryBound(to: cef_base_ref_counted_t.self)
        defer { _ = base.pointee.release?(base) }
        parameters.pointee.set_string = { dictionary, key, value in
            guard let dictionary else { return 0 }
            return MainActor.assumeIsolated {
                let probe = CefNativePointerInputTests.owner(dictionary)
                guard !probe.rejectParameter else { return 0 }
                probe.strings[CefNativePointerInputTests.text(key)] = CefNativePointerInputTests.text(value)
                return 1
            }
        }
        parameters.pointee.set_double = { dictionary, key, value in
            guard let dictionary else { return 0 }
            return MainActor.assumeIsolated { CefNativePointerInputTests.owner(dictionary).numbers[CefNativePointerInputTests.text(key)] = value; return 1 }
        }
        parameters.pointee.set_int = { dictionary, key, value in
            guard let dictionary else { return 0 }
            return MainActor.assumeIsolated { CefNativePointerInputTests.owner(dictionary).integers[CefNativePointerInputTests.text(key)] = value; return 1 }
        }
        let host = UnsafeMutablePointer<cef_browser_host_t>.allocate(capacity: 1)
        host.initialize(to: cef_browser_host_t())
        defer { host.deinitialize(count: 1); host.deallocate() }
        host.pointee.execute_dev_tools_method = { _, _, method, dictionary in
            guard let dictionary else { return 0 }
            return MainActor.assumeIsolated {
                let probe = CefNativePointerInputTests.owner(dictionary)
                probe.method = CefNativePointerInputTests.text(method)
                let base = UnsafeMutableRawPointer(dictionary).assumingMemoryBound(to: cef_base_ref_counted_t.self)
                probe.sawTransferredReference = base.pointee.has_one_ref?(base) == 0
                // Emulate the CEF C API bridge consuming its CefRefPtr argument even on rejection.
                _ = base.pointee.release?(base)
                return probe.accept ? 1 : 0
            }
        }
        let event = try #require(CefNativePointerInput.events(atCSS: .init(x: 306.8, y: 220.75), clickCount: 2)?[1])
        let result = CefNativePointerInput.dispatch(event, host: host, parameters: parameters)
        probe.retainedFactoryReference = base.pointee.has_one_ref?(base) == 1
        return (result, probe)
    }
}
