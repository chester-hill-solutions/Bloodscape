import Foundation

/// Shutdown must run after the final browser callback, outside the main dispatch queue.
@MainActor
final class CefDeferredTermination {
    private var isScheduled = false

    func schedule(
        isReady: @escaping @MainActor () -> Bool,
        terminate: @escaping @MainActor () -> Void
    ) {
        guard !isScheduled else { return }
        isScheduled = true
        // cef_shutdown can enter a native run loop while waiting for queued cleanup.
        // A main-queue block prevents that nested loop from draining the same queue.
        // Schedule through the native run loop so both CEF's callback and GCD unwind.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isScheduled = false
                guard isReady() else { return }
                terminate()
            }
        }
    }
}
