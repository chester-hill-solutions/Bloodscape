import AppKit
import BaseKit
import SwiftUI

/// The find bar: a thin strip over the panes, opened by ⌘F.
///
/// Two limits of the engine shape everything here, and both are stated rather than worked around:
///
///   * **There is no match count.** The kit exposes no result callback, so "2 of 7" cannot be shown and
///     must not be faked — counting matches on the page would be a second source of truth for what the
///     engine is actually highlighting. The bar therefore offers **Next** and **Previous**, never a
///     number.
///   * **There is no stop.** Escape is handled above every overlay by `EscapeToDismiss`, and dismissal
///     ends the session as *best effort* by issuing an empty search (`BrowserController.dismissFind`),
///     because the kit exposes no `StopFinding`. Whether the highlight clears is not observable here.
///
/// Focusing the field is the same problem the address bar already solved: the CEF view holds first
/// responder, so a bare `FocusState` is not enough and the request has to be applied in two places —
/// see ``applyPendingFocusRequest``.
public struct FindBar: View {
    @Bindable var controller: BrowserController

    /// Owned here rather than in the controller: focus is a view concern, and a `FocusState` cannot live
    /// in an observable model. The controller only *asks* (`findFocusRequest`); this view decides how to
    /// honour it — the same division `OmniboxBar` uses.
    @FocusState private var isFieldFocused: Bool

    /// The ⇧Enter monitor's token. `@State` so it is removed when the bar goes away — a leaked monitor
    /// would keep handling keys for a view that no longer exists. The same shape as `OmniboxBar`'s
    /// Escape monitor.
    @State private var shiftReturnMonitor: Any?

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            TextField("Find in page", text: $controller.findQuery)
                .textFieldStyle(.plain)
                .frame(width: 200)
                .focused($isFieldFocused)
                // Enter is **next** — the direction a person means when they keep pressing it. ⇧Enter is
                // previous and needs the monitor below, because `onSubmit` is handed no modifiers and so
                // cannot tell the two apart.
                .onSubmit { controller.submitFind(forward: true) }
                .onAppear { applyPendingFocusRequest() }
                .onChange(of: controller.findFocusRequest) { _ in applyPendingFocusRequest() }

            Button {
                controller.submitFind(forward: true)
            } label: {
                Image(systemName: "chevron.down")
            }
            .help("Next match (Return)")
            .disabled(controller.findQuery.isEmpty)

            Button {
                controller.submitFind(forward: false)
            } label: {
                Image(systemName: "chevron.up")
            }
            .help("Previous match (⇧Return)")
            .disabled(controller.findQuery.isEmpty)

            Button("Done") { controller.dismissFind() }
                .help("Close the find bar (Escape)")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .onAppear { installShiftReturnMonitor() }
        .onDisappear {
            if let shiftReturnMonitor { NSEvent.removeMonitor(shiftReturnMonitor) }
            shiftReturnMonitor = nil
        }
    }

    /// Honours a focus request, whether it arrives while the bar is on screen or as ⌘F brings it back.
    ///
    /// Both entry points exist for one reason, and it is the same one `OmniboxBar` records: `onChange`
    /// alone misses the request that *reveals* the bar, because the bar was not in the view tree when the
    /// counter moved — it appears with the value already bumped, so `onAppear` is the only hook that can
    /// see it. The model's `appliedFindFocusRequest` is what keeps that on-appear path from also firing
    /// for a stale request, which would steal focus every time the bar appeared.
    private func applyPendingFocusRequest() {
        guard controller.findFocusRequest != controller.appliedFindFocusRequest else { return }
        controller.appliedFindFocusRequest = controller.findFocusRequest
        // Applied on the next runloop tick, not inline, and that is the fix for a real defect the address
        // bar already paid for: a `FocusState` set inside a view update is dropped. The difference is
        // between "the cursor is in the field" and "the field had focus for one frame".
        DispatchQueue.main.async {
            isFieldFocused = true
        }
    }

    /// ⇧Enter means *previous*, and a local monitor is the only thing that can see the modifier.
    ///
    /// `onSubmit` fires for Return but is handed no modifiers, so it cannot tell next from previous; it
    /// handles plain Return (above) and this consumes only the shifted key, so the two never both fire.
    /// Return is matched by key *code* — 36 — for the same reason Escape is matched that way in
    /// `OmniboxBar`: the character depends on the keyboard layout and the key must not.
    private func installShiftReturnMonitor() {
        guard shiftReturnMonitor == nil else { return }
        shiftReturnMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 36, event.modifierFlags.contains(.shift) else { return event }
            controller.submitFind(forward: false)
            return nil   // consumed, so the field's `onSubmit` does not also run and go forward
        }
    }
}
