import CCef
import CefKit
import EngineBridge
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

    /// A viewport capture, or a whole-document capture through a device-metrics override.
    ///
    /// The full-page path measures the document, sets the override, captures, and **always** clears
    /// the override before returning — on success, on a failed command, and on timeout. A page that
    /// resizes itself during the capture is clamped rather than retried forever.
    ///
    /// `cssWidth`/`cssHeight` are the viewport capture's own CSS area, supplied by the tab because it
    /// owns the view and the page zoom. They are **not** the delivered image's pixels: the renderer
    /// captures the view (which may include a classic scrollbar gutter) and the image may then be
    /// downscaled. Keeping that geometry here means the tab does not assemble a capture itself.
    static func png(
        fullPage: Bool,
        browserID: Int32,
        cssWidth: Int? = nil,
        cssHeight: Int? = nil,
        timeout: Duration
    ) async -> EnginePageCapture? {
        guard browserID >= 0, timeout > .zero, !Task.isCancelled else { return nil }
        guard fullPage else {
            guard let png = await png(browserID: browserID, timeout: timeout) else { return nil }
            return EnginePageCapture(png: png, cssWidth: cssWidth, cssHeight: cssHeight)
        }
        return await CefFullPageCaptureBox().run(browserID: browserID, timeout: timeout)
    }

    /// The document's CSS size from `Page.getLayoutMetrics`, or `nil` for a malformed result.
    static func metrics(fromJSON data: Data?) -> (width: Int, height: Int)? {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let size = (object["cssContentSize"] as? [String: Any])
            ?? (object["contentSize"] as? [String: Any])
        guard let size,
              let width = (size["width"] as? NSNumber)?.doubleValue,
              let height = (size["height"] as? NSNumber)?.doubleValue,
              width.isFinite, height.isFinite, height > 0 else { return nil }
        return (min(max(1, Int(width.rounded(.up))), 10_000), Int(height.rounded(.up)))
    }

    /// The CSS height a full-page capture will ask CEF to render, clamped so one tall document
    /// cannot allocate an unbounded bitmap.
    static func clampedHeight(_ pageHeight: Int) -> Int {
        min(max(0, pageHeight), maximumFullPageHeight)
    }
}

/// The largest CSS height a full-page capture will ask CEF to render. A taller document is clamped
/// and reported as truncated rather than allocating an unbounded bitmap.
///
/// **16 000, not the 20 000 first proposed.** Measured on the pinned CEF: a 20 000 px override at
/// device scale 1 asked the GPU for a texture taller than its 16 384 px limit, and the GPU process
/// was restarted. 16 000 stays under the limit with room for the page width.
private let maximumFullPageHeight = 16_000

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

/// A DevTools parameter value for the fixed commands this file sends. No caller-supplied method or
/// script crosses here; the values are dimensions, flags and the literal PNG format.
private enum CefParameter {
    case string(String)
    case bool(Bool)
    case int(Int32)
    case double(Double)
}

/// The full-page capture state machine: layout metrics → metrics override → capture → clear.
///
/// One observer stays registered for the whole sequence. Every exit — success, a failed command, a
/// timeout — sends `Emulation.clearDeviceMetricsOverride` if an override was applied, so a capture
/// cannot leave the tab at a synthetic size.
@MainActor
private final class CefFullPageCaptureBox {
    private enum Step { case layout, override, capture, clear }

    private var continuation: CheckedContinuation<EnginePageCapture?, Never>?
    private var deadline: Task<Void, Never>?
    private var registration: CefCaptureRegistration?
    private var expectedMessageID: Int32 = 0
    private var earlyResult: (id: Int32, success: Bool, data: Data?)?
    private var step: Step = .layout
    private var browserID: Int32 = -1
    private var pageWidth = 0
    private var pageHeight = 0
    private var capturedHeight = 0
    private var isTruncated = false
    private var overrideActive = false
    private var pendingPNG: Data?
    private var attempts = 0

    func run(browserID: Int32, timeout: Duration) async -> EnginePageCapture? {
        self.browserID = browserID
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            deadline = Task { @MainActor [weak self] in
                try? await Task.sleep(for: min(timeout, .seconds(30)))
                self?.timedOut()
            }
            guard start(browserID: browserID) else { finish(nil); return }
        }
    }

    private func start(browserID: Int32) -> Bool {
        guard let browser = cef_browser_host_get_browser_by_identifier(browserID) else { return false }
        defer { releaseCaptureReference(browser) }
        guard let host = browser.pointee.get_host?(browser) else { return false }
        defer { releaseCaptureReference(host) }
        guard let add = host.pointee.add_dev_tools_message_observer else { return false }

        let opaque = Unmanaged.passRetained(self).toOpaque()
        guard let allocation = ccef_object_alloc(
            MemoryLayout<cef_dev_tools_message_observer_t>.stride,
            opaque,
            releaseFullPageCaptureBox
        ) else {
            Unmanaged<CefFullPageCaptureBox>.fromOpaque(opaque).release()
            return false
        }
        let observer = allocation.assumingMemoryBound(to: cef_dev_tools_message_observer_t.self)
        let base = allocation.assumingMemoryBound(to: cef_base_ref_counted_t.self)
        defer { _ = base.pointee.release?(base) }

        observer.pointee.on_dev_tools_method_result = { observer, browser, messageID, success, result, resultSize in
            if let browser { releaseCaptureReference(browser) }
            guard let observer, let opaque = ccef_object_get_swift(UnsafeMutableRawPointer(observer)) else { return }
            let box = Unmanaged<CefFullPageCaptureBox>.fromOpaque(opaque).takeUnretainedValue()
            let payload = result.map { Data(bytes: $0, count: resultSize) }
            MainActor.assumeIsolated {
                box.received(messageID: messageID, success: success != 0, payload: payload)
            }
        }

        base.pointee.add_ref?(base)
        guard let reference = add(host, observer) else { return false }
        registration = CefCaptureRegistration(reference)

        // Ask for the document's own metrics first. The override cannot be computed until this
        // answers, which is why the sequence is a state machine rather than one batch.
        let id = send("Page.getLayoutMetrics", params: [:])
        guard id > 0 else { return false }
        expectedMessageID = id
        if let early = earlyResult, early.id == id {
            earlyResult = nil
            received(messageID: early.id, success: early.success, payload: early.data)
        }
        return true
    }

    private func received(messageID: Int32, success: Bool, payload: Data?) {
        guard continuation != nil else { return }
        if expectedMessageID == 0 {
            earlyResult = (messageID, success, payload)
            return
        }
        guard messageID == expectedMessageID else { return }
        guard success else {
            failOrRetry()
            return
        }

        switch step {
        case .layout:
            guard let metrics = CefPageCapture.metrics(fromJSON: payload) else {
                failOrRetry()
                return
            }
            pageHeight = metrics.height
            pageWidth = metrics.width
            capturedHeight = CefPageCapture.clampedHeight(pageHeight)
            isTruncated = pageHeight > capturedHeight
            let id = send("Emulation.setDeviceMetricsOverride", params: [
                "width": .int(Int32(metrics.width)),
                "height": .int(Int32(capturedHeight)),
                "deviceScaleFactor": .double(1),
                "mobile": .bool(false),
            ])
            guard id > 0 else { failOrRetry(); return }
            expectedMessageID = id
            step = .override

        case .override:
            overrideActive = true
            let id = send("Page.captureScreenshot", params: [
                "format": .string("png"),
                // The override is the capture size. `captureBeyondViewport: true` was measured to
                // ignore it and ask the renderer for the full 30 000 px document, which exceeds the
                // 16 384 px texture limit and kills the GPU process. The override path captures the
                // viewport it just set, so this stays false.
                "captureBeyondViewport": .bool(false),
            ])
            guard id > 0 else { failOrRetry(); return }
            expectedMessageID = id
            step = .capture

        case .capture:
            pendingPNG = Self.imageData(fromJSON: payload)
            // Send the clear before finishing, and wait for its result. If the capture itself failed,
            // the clear still has to happen; `pendingPNG` stays nil and the result is a refusal.
            let id = send("Emulation.clearDeviceMetricsOverride", params: [:])
            guard id > 0 else {
                overrideActive = false
                if let png = pendingPNG { finish(result(from: png)) } else { failOrRetry() }
                return
            }
            expectedMessageID = id
            step = .clear

        case .clear:
            overrideActive = false
            if let png = pendingPNG {
                finish(result(from: png))
            } else {
                failOrRetry()
            }
        }
    }

    /// A capture of a tall page can fail once while the renderer is still painting. Retry the
    /// sequence once after clearing the override; a second failure is reported honestly.
    private func failOrRetry() {
        guard attempts == 0 else {
            clearAndFinish(nil)
            return
        }
        attempts += 1
        if overrideActive {
            overrideActive = false
            _ = send("Emulation.clearDeviceMetricsOverride", params: [:])
        }
        step = .layout
        pendingPNG = nil
        expectedMessageID = 0
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, self.continuation != nil else { return }
            let id = self.send("Page.getLayoutMetrics", params: [:])
            guard id > 0 else {
                self.clearAndFinish(nil)
                return
            }
            self.expectedMessageID = id
        }
    }

    private func timedOut() {
        clearAndFinish(nil)
    }

    private func clearAndFinish(_ result: EnginePageCapture?) {
        if overrideActive {
            overrideActive = false
            _ = send("Emulation.clearDeviceMetricsOverride", params: [:])
        }
        finish(result)
    }

    private func finish(_ result: EnginePageCapture?) {
        guard let pending = continuation else { return }
        continuation = nil
        deadline?.cancel()
        deadline = nil
        if let registration {
            self.registration = nil
            Task { @MainActor in _ = registration }
        }
        pending.resume(returning: result)
    }

    private func result(from png: Data) -> EnginePageCapture {
        EnginePageCapture(
            png: png,
            pageHeight: pageHeight,
            capturedHeight: capturedHeight,
            isTruncated: isTruncated,
            cssWidth: pageWidth > 0 ? pageWidth : nil,
            cssHeight: capturedHeight > 0 ? capturedHeight : nil
        )
    }

    /// Sends one fixed DevTools command and returns its message id, or `0` when it was refused.
    private func send(_ method: String, params: [String: CefParameter]) -> Int32 {
        guard browserID >= 0,
              let browser = cef_browser_host_get_browser_by_identifier(browserID) else { return 0 }
        defer { releaseCaptureReference(browser) }
        guard let host = browser.pointee.get_host?(browser) else { return 0 }
        defer { releaseCaptureReference(host) }
        guard let execute = host.pointee.execute_dev_tools_method,
              let parameters = cef_dictionary_value_create() else { return 0 }
        defer { releaseCaptureReference(parameters) }

        for (key, value) in params {
            guard Self.set(value, key: key, in: parameters) else { return 0 }
        }

        var methodString = cef_string_t()
        defer { ccef_string_clear(&methodString) }
        guard CefNativeTextInsertion.set(method, into: &methodString) else { return 0 }

        let parameterBase = UnsafeMutableRawPointer(parameters)
            .assumingMemoryBound(to: cef_base_ref_counted_t.self)
        parameterBase.pointee.add_ref?(parameterBase)
        return execute(host, 0, &methodString, parameters)
    }

    private static func set(
        _ value: CefParameter,
        key: String,
        in dictionary: UnsafeMutablePointer<cef_dictionary_value_t>
    ) -> Bool {
        var keyString = cef_string_t()
        defer { ccef_string_clear(&keyString) }
        guard CefNativeTextInsertion.set(key, into: &keyString) else { return false }
        switch value {
        case .string(let raw):
            var valueString = cef_string_t()
            defer { ccef_string_clear(&valueString) }
            guard CefNativeTextInsertion.set(raw, into: &valueString) else { return false }
            return dictionary.pointee.set_string?(dictionary, &keyString, &valueString) == 1
        case .bool(let raw):
            return dictionary.pointee.set_bool?(dictionary, &keyString, raw ? 1 : 0) == 1
        case .int(let raw):
            return dictionary.pointee.set_int?(dictionary, &keyString, raw) == 1
        case .double(let raw):
            return dictionary.pointee.set_double?(dictionary, &keyString, raw) == 1
        }
    }

    private static func imageData(fromJSON data: Data?) -> Data? {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base64 = object["data"] as? String else { return nil }
        return Data(base64Encoded: base64)
    }
}

private let releaseFullPageCaptureBox: @convention(c) (UnsafeMutableRawPointer?) -> Void = { opaque in
    guard let opaque else { return }
    Unmanaged<CefFullPageCaptureBox>.fromOpaque(opaque).release()
}
