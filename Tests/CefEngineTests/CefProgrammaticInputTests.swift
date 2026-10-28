import CCef
import Foundation
import Testing

@testable import CefEngine

@MainActor
private final class FocusParameterProbe {
    var enabled: Int32?
    var key = ""
    var method = ""
    var accepts = true
    var rejectsParameter = false
    var transferredReference = false
    var factoryReference = false
    var destroyed = false
}

private let releaseFocusParameterProbe: @convention(c) (UnsafeMutableRawPointer?) -> Void = { opaque in
    guard let opaque else { return }
    let probe = Unmanaged<FocusParameterProbe>.fromOpaque(opaque).takeRetainedValue()
    MainActor.assumeIsolated { probe.destroyed = true }
}

@MainActor
@Suite("Programmatic page activation ends at handback without native focus")
struct CefProgrammaticInputTests {
    @Test("activation waits for the matching actual method result before granting readiness")
    func matchingAcknowledgementIsRequired() async throws {
        let gate = CefProgrammaticInputGate()
        var issued = false, completed = false
        let wait = Task { @MainActor in
            let ready = await gate.begin(timeout: .seconds(1)) { issued = true; return 42 }
            completed = true
            return ready
        }
        defer { wait.cancel() }
        try await until { issued }
        #expect(!completed && !gate.isReady)
        gate.received(messageID: 41, success: true)
        #expect(!gate.isReady)
        gate.received(messageID: 42, success: true)
        #expect(await wait.value)
        #expect(gate.isReady)
        gate.invalidate()
        #expect(!gate.isReady)
    }

    @Test("protocol failure and immediate CEF rejection never grant readiness")
    func failedActivationIsRefused() async throws {
        let gate = CefProgrammaticInputGate()
        var issued = false
        let wait = Task { @MainActor in await gate.begin(timeout: .seconds(1)) { issued = true; return 8 } }
        defer { wait.cancel() }
        try await until { issued }
        gate.received(messageID: 8, success: false)
        #expect(await wait.value == false)
        #expect(!gate.isReady)
        let rejected = await gate.begin(timeout: .seconds(1)) { 0 }
        #expect(!rejected && !gate.isReady)
        #expect(!CefNativeProgrammaticFocus.setEnabled(true, browserID: -1))
    }

    @Test("activation has a bounded deadline and zero budget does not issue a command")
    func missingAcknowledgementTimesOut() async {
        let gate = CefProgrammaticInputGate()
        let timedOut = await gate.begin(timeout: .milliseconds(5)) { 22 }
        #expect(!timedOut && !gate.isReady)
        gate.received(messageID: 22, success: true)
        #expect(!gate.isReady)
        var issued = false
        let noBudget = await gate.begin(timeout: .zero) { issued = true; return 23 }
        #expect(!noBudget && !issued)
    }

    @Test("task cancellation refuses activation and a late result cannot revive it")
    func cancellationDropsLateAcknowledgement() async throws {
        let gate = CefProgrammaticInputGate()
        var issued = false
        let wait = Task { @MainActor in await gate.begin(timeout: .seconds(1)) { issued = true; return 30 } }
        defer { wait.cancel() }
        try await until { issued }
        wait.cancel()
        #expect(await wait.value == false)
        gate.received(messageID: 30, success: true)
        #expect(!gate.isReady)
    }

    @Test("handback invalidates a pending activation before any late result is processed")
    func resetCancelsPendingActivation() async throws {
        let gate = CefProgrammaticInputGate()
        var issued = false
        let wait = Task { @MainActor in await gate.begin(timeout: .seconds(1)) { issued = true; return 31 } }
        defer { wait.cancel() }
        try await until { issued }
        gate.invalidate()
        #expect(await wait.value == false)
        gate.received(messageID: 31, success: true)
        #expect(!gate.isReady)
    }

    @Test("a new activation supersedes the old wait and accepts an early result for its returned ID")
    func supersededWaitAndEarlyActualID() async throws {
        let gate = CefProgrammaticInputGate()
        var issued = false
        let old = Task { @MainActor in await gate.begin(timeout: .seconds(1)) { issued = true; return 40 } }
        defer { old.cancel() }
        try await until { issued }
        let ready = await gate.begin(timeout: .seconds(1)) {
            gate.received(messageID: 40, success: true)
            gate.received(messageID: 99, success: true)
            return 99
        }
        #expect(await old.value == false)
        #expect(ready && gate.isReady)
        gate.invalidate()
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock().now.advanced(by: .seconds(1))
        while !condition(), ContinuousClock().now < deadline { await Task.yield() }
        try #require(condition())
    }

    @Test("the fixed C API command enables and disables with balanced references on success and rejection")
    func fixedCommandAndOwnership() throws {
        for enabled in [true, false] {
            for accepted in [true, false] {
                let (result, probe) = try dispatchProbe(enabled: enabled, accepted: accepted)
                #expect(result == accepted)
                #expect(probe.method == "Emulation.setFocusEmulationEnabled")
                #expect(probe.key == "enabled" && probe.enabled == (enabled ? 1 : 0))
                #expect(probe.transferredReference && probe.factoryReference && probe.destroyed)
            }
        }
    }

    @Test("parameter failure never executes or transfers a reference and still frees its dictionary")
    func rejectedParameterDoesNotLeak() throws {
        let (result, probe) = try dispatchProbe(enabled: true, accepted: true, rejectParameter: true)
        #expect(!result && probe.method.isEmpty)
        #expect(!probe.transferredReference && probe.factoryReference && probe.destroyed)
    }

    private static func text(_ value: UnsafePointer<cef_string_t>?) -> String {
        guard let value, let characters = value.pointee.str else { return "" }
        return String(decoding: UnsafeBufferPointer(start: characters, count: value.pointee.length), as: UTF16.self)
    }

    private static func owner(_ value: UnsafeMutablePointer<cef_dictionary_value_t>) -> FocusParameterProbe {
        let opaque = ccef_object_get_swift(UnsafeMutableRawPointer(value))!
        return Unmanaged<FocusParameterProbe>.fromOpaque(opaque).takeUnretainedValue()
    }

    private func dispatchProbe(enabled: Bool, accepted: Bool,
                               rejectParameter: Bool = false) throws -> (Bool, FocusParameterProbe) {
        let probe = FocusParameterProbe()
        probe.accepts = accepted
        probe.rejectsParameter = rejectParameter
        let opaque = Unmanaged.passRetained(probe).toOpaque()
        let allocation = ccef_object_alloc(MemoryLayout<cef_dictionary_value_t>.stride, opaque, releaseFocusParameterProbe)
        if allocation == nil { Unmanaged<FocusParameterProbe>.fromOpaque(opaque).release() }
        let parameters = try #require(allocation).assumingMemoryBound(to: cef_dictionary_value_t.self)
        let base = UnsafeMutableRawPointer(parameters).assumingMemoryBound(to: cef_base_ref_counted_t.self)
        defer { _ = base.pointee.release?(base) }
        parameters.pointee.set_bool = { dictionary, key, enabled in
            guard let dictionary else { return 0 }
            return MainActor.assumeIsolated {
                let probe = CefProgrammaticInputTests.owner(dictionary)
                guard !probe.rejectsParameter else { return 0 }
                probe.key = CefProgrammaticInputTests.text(key)
                probe.enabled = enabled
                return 1
            }
        }
        let host = UnsafeMutablePointer<cef_browser_host_t>.allocate(capacity: 1)
        host.initialize(to: cef_browser_host_t())
        defer { host.deinitialize(count: 1); host.deallocate() }
        host.pointee.execute_dev_tools_method = { _, _, method, dictionary in
            guard let dictionary else { return 0 }
            return MainActor.assumeIsolated {
                let probe = CefProgrammaticInputTests.owner(dictionary)
                probe.method = CefProgrammaticInputTests.text(method)
                let base = UnsafeMutableRawPointer(dictionary).assumingMemoryBound(to: cef_base_ref_counted_t.self)
                probe.transferredReference = base.pointee.has_one_ref?(base) == 0
                _ = base.pointee.release?(base)
                return probe.accepts ? 1 : 0
            }
        }
        let result = CefNativeProgrammaticFocus.dispatch(enabled: enabled, host: host, parameters: parameters)
        probe.factoryReference = base.pointee.has_one_ref?(base) == 1
        return (result, probe)
    }
}
