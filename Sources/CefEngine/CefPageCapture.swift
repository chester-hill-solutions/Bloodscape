import CCef
import CefKit
import Foundation

/// The pixels CEF's renderer produced for one page, through the **in-process** DevTools dispatcher.
///
/// This is the only way to photograph a windowed tab. The page is composited by Chromium, not drawn
/// by AppKit, so snapshotting the `NSView` yields a blank bitmap — measured: a white 1200×736 PNG.
/// `Page.captureScreenshot` asks the renderer instead.
///
/// `execute_dev_tools_method` only reports that a command was *accepted*; the answer arrives later on
/// a DevTools message observer. That is why this type exists at all: it owns one observer for exactly
/// one call, matches the result by message id, and resolves a single continuation. No caller can name
/// another method, supply script, or open a DevTools socket through it.
///
/// It does not require `remote_debugging_port`. In-process dispatch is not a debugging session, so
/// `navigator.webdriver` is unaffected — which matters, because that flag is why CDP stays off.
@MainActor
enum CefPageCapture {
    static func png(browserID: Int32, timeout: Duration) async -> Data? {
        guard browserID >= 0, timeout > .zero, !Task.isCancelled else { return nil }
        return await CefCaptureBox().run(browserID: browserID, timeout: timeout)
    }
}

/// Balances `Unmanaged.passRetained(self)` when CEF destroys the observer.
private let releaseCaptureBox: @convention(c) (UnsafeMutableRawPointer?) -> Void = { opaque in
    guard let opaque else { return }
    Unmanaged<CefCaptureBox>.fromOpaque(opaque).release()
}

/// CEF registrations use atomic refcounts and destroy their implementation on the UI thread. The
/// immutable wrapper lets ARC release the registration without an actor-isolated deinitializer.
private final class CefCaptureRegistration: @unchecked Sendable {
    private let reference: UnsafeMutablePointer<cef_registration_t>
    init(_ reference: UnsafeMutablePointer<cef_registration_t>) { self.reference = reference }
    deinit { releaseCaptureReference(reference) }
}

private func releaseCaptureReference<T>(_ reference: UnsafeMutablePointer<T>) {
    let base = UnsafeMutableRawPointer(reference).assumingMemoryBound(to: cef_base_ref_counted_t.self)
    _ = base.pointee.release?(base)
}

@MainActor
private final class CefCaptureBox {
    private var continuation: CheckedContinuation<Data?, Never>?
    private var deadline: Task<Void, Never>?
    private var registration: CefCaptureRegistration?
    private var expectedMessageID: Int32 = 0
    private var earlyResult: (id: Int32, data: Data?)?

    func run(browserID: Int32, timeout: Duration) async -> Data? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            deadline = Task { @MainActor [weak self] in
                try? await Task.sleep(for: min(timeout, .seconds(10)))
                self?.finish(nil)
            }
            guard start(browserID: browserID) else { finish(nil); return }
        }
    }

    /// Registers the observer and issues the capture. `false` means the command was never accepted,
    /// which is a refusal rather than a blank picture.
    private func start(browserID: Int32) -> Bool {
        guard let browser = cef_browser_host_get_browser_by_identifier(browserID) else { return false }
        defer { releaseCaptureReference(browser) }
        guard let host = browser.pointee.get_host?(browser) else { return false }
        defer { releaseCaptureReference(host) }
        guard let add = host.pointee.add_dev_tools_message_observer,
              let execute = host.pointee.execute_dev_tools_method,
              let parameters = cef_dictionary_value_create() else { return false }
        defer { releaseCaptureReference(parameters) }

        let opaque = Unmanaged.passRetained(self).toOpaque()
        guard let allocation = ccef_object_alloc(
            MemoryLayout<cef_dev_tools_message_observer_t>.stride,
            opaque,
            releaseCaptureBox
        ) else {
            Unmanaged<CefCaptureBox>.fromOpaque(opaque).release()
            return false
        }
        let observer = allocation.assumingMemoryBound(to: cef_dev_tools_message_observer_t.self)
        let base = allocation.assumingMemoryBound(to: cef_base_ref_counted_t.self)
        defer { _ = base.pointee.release?(base) }

        observer.pointee.on_dev_tools_method_result = { observer, browser, messageID, success, result, resultSize in
            // The browser reference belongs to this callback; drop it before doing anything else.
            if let browser { releaseCaptureReference(browser) }
            guard let observer, let opaque = ccef_object_get_swift(UnsafeMutableRawPointer(observer)) else { return }
            let box = Unmanaged<CefCaptureBox>.fromOpaque(opaque).takeUnretainedValue()
            // `result` is a borrowed UTF-8 JSON buffer, not a CEF dictionary: copy it inside the
            // callback, because CEF invalidates it as soon as this returns.
            let payload = success != 0
                ? CefCaptureBox.imageData(fromJSON: result.map { Data(bytes: $0, count: resultSize) })
                : nil
            MainActor.assumeIsolated { box.received(messageID: messageID, data: payload) }
        }

        var method = cef_string_t(), formatKey = cef_string_t(), formatValue = cef_string_t()
        var beyondKey = cef_string_t()
        defer {
            ccef_string_clear(&method)
            ccef_string_clear(&formatKey)
            ccef_string_clear(&formatValue)
            ccef_string_clear(&beyondKey)
        }
        guard CefNativeTextInsertion.set("Page.captureScreenshot", into: &method),
              CefNativeTextInsertion.set("format", into: &formatKey),
              CefNativeTextInsertion.set("png", into: &formatValue),
              CefNativeTextInsertion.set("captureBeyondViewport", into: &beyondKey),
              parameters.pointee.set_string?(parameters, &formatKey, &formatValue) == 1,
              parameters.pointee.set_bool?(parameters, &beyondKey, 0) == 1 else { return false }

        base.pointee.add_ref?(base) // Transfer one observer reference to CEF; keep ours for the defer.
        guard let reference = add(host, observer) else { return false }
        registration = CefCaptureRegistration(reference)

        // CefRefPtr arguments transfer one C API reference into CEF. Keep our factory reference for
        // the defer and hand a second one to the call, including its failed-validation path.
        let parameterBase = UnsafeMutableRawPointer(parameters)
            .assumingMemoryBound(to: cef_base_ref_counted_t.self)
        parameterBase.pointee.add_ref?(parameterBase)
        let messageID = execute(host, 0, &method, parameters)
        guard messageID > 0 else { return false }

        expectedMessageID = messageID
        if let early = earlyResult, early.id == messageID {
            earlyResult = nil
            finish(early.data)
        }
        return true
    }

    private func received(messageID: Int32, data: Data?) {
        guard continuation != nil else { return }
        // CEF can synchronously answer before `execute_dev_tools_method` returns its actual id.
        if expectedMessageID == 0 {
            earlyResult = (messageID, data)
            return
        }
        guard messageID == expectedMessageID else { return }
        finish(data)
    }

    private func finish(_ data: Data?) {
        guard let pending = continuation else { return }
        continuation = nil
        deadline?.cancel()
        deadline = nil

        // Releasing the registration destroys the observer we are standing inside of when this is
        // called from the result callback. Hand it to the next run-loop turn so the C callback has
        // returned before its own object goes away.
        if let registration {
            self.registration = nil
            Task { @MainActor in _ = registration }
        }
        pending.resume(returning: data)
    }

    /// Reads `result["data"]` — the base64 PNG — from the DevTools JSON result.
    ///
    /// CEF hands the callback a UTF-8 JSON object, so this is plain JSON parsing rather than CEF
    /// value access; the buffer is copied by the caller before the callback returns.
    private static func imageData(fromJSON data: Data?) -> Data? {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base64 = object["data"] as? String else { return nil }
        return Data(base64Encoded: base64)
    }
}
