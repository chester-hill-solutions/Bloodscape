import CCef
import Foundation

/// One pending activation, never a queue of input. An observer can only resolve this barrier;
/// the caller still validates authority and delivers input after the await.
@MainActor
final class CefProgrammaticInputGate {
    private struct Pending {
        let generation: UInt64
        let continuation: CheckedContinuation<Bool, Never>
        var messageID: Int32?
        var earlyResult: (id: Int32, success: Bool)?
    }
    private var generation: UInt64 = 0
    private var pending: Pending?
    private var deadline: Task<Void, Never>?
    private(set) var isReady = false

    func begin(timeout: Duration, issue: @MainActor () -> Int32) async -> Bool {
        invalidate()
        guard timeout > .zero, !Task.isCancelled else { return false }
        let generation = self.generation
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                pending = Pending(generation: generation, continuation: continuation)
                deadline = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: min(timeout, .seconds(5))) } catch { return }
                    self?.finish(generation: generation, success: false)
                }
                let actualID = issue()
                guard pending?.generation == generation else { return }
                guard actualID > 0 else { finish(generation: generation, success: false); return }
                pending?.messageID = actualID
                if let early = pending?.earlyResult, early.id == actualID {
                    finish(generation: generation, success: early.success)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(generation: generation, success: false) }
        }
    }

    func received(messageID: Int32, success: Bool) {
        guard let current = pending else { return }
        if let expected = current.messageID {
            guard expected == messageID else { return }
            finish(generation: current.generation, success: success)
        } else {
            // CEF can synchronously answer before ExecuteDevToolsMethod returns its actual ID.
            // Store only one scalar result; unrelated messages can never grant readiness.
            pending?.earlyResult = (messageID, success)
        }
    }

    func invalidate() {
        if let current = pending { finish(generation: current.generation, success: false) }
        generation &+= 1
        isReady = false
    }

    private func finish(generation: UInt64, success: Bool) {
        guard let current = pending, current.generation == generation else { return }
        pending = nil
        deadline?.cancel()
        deadline = nil
        isReady = success
        current.continuation.resume(returning: success)
    }
}

@MainActor
private final class CefInputObserverBox {
    weak var gate: CefProgrammaticInputGate?
    init(gate: CefProgrammaticInputGate) { self.gate = gate }
}

private let releaseInputObserverBox: @convention(c) (UnsafeMutableRawPointer?) -> Void = { opaque in
    guard let opaque else { return }
    Unmanaged<CefInputObserverBox>.fromOpaque(opaque).release()
}

/// CEF registrations use atomic refcounts and destroy their implementation on the UI thread.
/// The immutable wrapper lets ARC release the registration without an actor-isolated deinitializer.
private final class CefInputRegistration: @unchecked Sendable {
    private let reference: UnsafeMutablePointer<cef_registration_t>
    init(_ reference: UnsafeMutablePointer<cef_registration_t>) { self.reference = reference }
    deinit { releaseInputReference(reference) }
}

private func releaseInputReference<T>(_ reference: UnsafeMutablePointer<T>) {
    let base = UnsafeMutableRawPointer(reference).assumingMemoryBound(to: cef_base_ref_counted_t.self)
    _ = base.pointee.release?(base)
}

@MainActor
final class CefProgrammaticInputSession {
    private let browserID: Int32
    private let gate = CefProgrammaticInputGate()
    private var registration: CefInputRegistration?
    private var generation: UInt64 = 0
    private var mayBeEnabled = false
    var isReady: Bool { gate.isReady }

    init(browserID: Int32) { self.browserID = browserID }

    func begin(timeout: Duration) async -> Bool {
        generation &+= 1
        let generation = self.generation
        guard timeout > .zero, !Task.isCancelled, ensureRegistration() else { gate.invalidate(); return false }
        let ready = await gate.begin(timeout: timeout) {
            mayBeEnabled = true
            return CefNativeProgrammaticFocus.request(enabled: true, browserID: browserID)
        }
        guard generation == self.generation else { return false }
        guard ready, !Task.isCancelled else { end(); return false }
        return true
    }

    func end() {
        generation &+= 1
        gate.invalidate() // Resolve waiters before disabling; no late ACK can restore readiness.
        if mayBeEnabled {
            mayBeEnabled = !CefNativeProgrammaticFocus.setEnabled(false, browserID: browserID)
        }
        registration = nil
    }

    /// The renderer is already closing. Release CEF-owned observer references before the runtime
    /// can unload its framework, without sending another command to a dying browser.
    func browserClosed() {
        generation &+= 1
        gate.invalidate()
        mayBeEnabled = false
        registration = nil
    }

    private func ensureRegistration() -> Bool {
        if registration != nil { return true }
        guard browserID >= 0, let browser = cef_browser_host_get_browser_by_identifier(browserID) else { return false }
        defer { releaseInputReference(browser) }
        guard let host = browser.pointee.get_host?(browser) else { return false }
        defer { releaseInputReference(host) }
        guard let add = host.pointee.add_dev_tools_message_observer else { return false }
        let box = CefInputObserverBox(gate: gate)
        let opaque = Unmanaged.passRetained(box).toOpaque()
        guard let allocation = ccef_object_alloc(MemoryLayout<cef_dev_tools_message_observer_t>.stride,
                                                 opaque, releaseInputObserverBox) else {
            Unmanaged<CefInputObserverBox>.fromOpaque(opaque).release()
            return false
        }
        let observer = allocation.assumingMemoryBound(to: cef_dev_tools_message_observer_t.self)
        let base = allocation.assumingMemoryBound(to: cef_base_ref_counted_t.self)
        defer { _ = base.pointee.release?(base) }
        observer.pointee.on_dev_tools_method_result = { observer, browser, messageID, success, _, _ in
            if let browser { releaseInputReference(browser) }
            guard let observer, let opaque = ccef_object_get_swift(UnsafeMutableRawPointer(observer)) else { return }
            let box = Unmanaged<CefInputObserverBox>.fromOpaque(opaque).takeUnretainedValue()
            MainActor.assumeIsolated { box.gate?.received(messageID: messageID, success: success != 0) }
        }
        observer.pointee.on_dev_tools_agent_detached = { observer, browser in
            if let browser { releaseInputReference(browser) }
            guard let observer, let opaque = ccef_object_get_swift(UnsafeMutableRawPointer(observer)) else { return }
            let box = Unmanaged<CefInputObserverBox>.fromOpaque(opaque).takeUnretainedValue()
            MainActor.assumeIsolated { box.gate?.invalidate() }
        }
        base.pointee.add_ref?(base) // Transfer one observer reference to CEF; retain ours for defer.
        guard let reference = add(host, observer) else { return false }
        registration = CefInputRegistration(reference)
        return true
    }
}

/// One fixed browser-owned activation bit for programmatic input. This activates the page inside
/// Chromium without moving Cocoa's first responder or activating the app/window. No caller can name
/// another method, supply script, or open a DevTools socket through this helper.
@MainActor
enum CefNativeProgrammaticFocus {
    // https://chromedevtools.github.io/devtools-protocol/tot/Emulation/#method-setFocusEmulationEnabled
    static func setEnabled(_ enabled: Bool, browserID: Int32) -> Bool {
        request(enabled: enabled, browserID: browserID) > 0
    }

    static func request(enabled: Bool, browserID: Int32) -> Int32 {
        guard browserID >= 0, let browser = cef_browser_host_get_browser_by_identifier(browserID) else { return 0 }
        defer { release(browser) }
        guard let host = browser.pointee.get_host?(browser) else { return 0 }
        defer { release(host) }
        guard let parameters = cef_dictionary_value_create() else { return 0 }
        defer { release(parameters) }
        return dispatchMessage(enabled: enabled, host: host, parameters: parameters)
    }

    /// Caller keeps the factory reference; the C API consumes a second reference even on rejection.
    static func dispatch(enabled: Bool, host: UnsafeMutablePointer<cef_browser_host_t>,
                         parameters: UnsafeMutablePointer<cef_dictionary_value_t>) -> Bool {
        dispatchMessage(enabled: enabled, host: host, parameters: parameters) > 0
    }

    private static func dispatchMessage(enabled: Bool, host: UnsafeMutablePointer<cef_browser_host_t>,
                                        parameters: UnsafeMutablePointer<cef_dictionary_value_t>) -> Int32 {
        guard let execute = host.pointee.execute_dev_tools_method else { return 0 }
        var method = cef_string_t(), key = cef_string_t()
        defer { ccef_string_clear(&method); ccef_string_clear(&key) }
        guard CefNativeTextInsertion.set("Emulation.setFocusEmulationEnabled", into: &method),
              CefNativeTextInsertion.set("enabled", into: &key),
              parameters.pointee.set_bool?(parameters, &key, enabled ? 1 : 0) == 1 else { return 0 }
        let base = UnsafeMutableRawPointer(parameters).assumingMemoryBound(to: cef_base_ref_counted_t.self)
        base.pointee.add_ref?(base)
        return execute(host, 0, &method, parameters)
    }

    private static func release<T>(_ reference: UnsafeMutablePointer<T>) {
        let base = UnsafeMutableRawPointer(reference).assumingMemoryBound(to: cef_base_ref_counted_t.self)
        _ = base.pointee.release?(base)
    }
}
