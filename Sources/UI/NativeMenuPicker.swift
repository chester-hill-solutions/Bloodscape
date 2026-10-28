import AppKit
import SwiftUI

/// A native menu control that accepts explicit keyboard focus even when macOS's optional
/// all-controls Tab navigation is off. Menu items retain their native accessibility semantics.
public struct NativeMenuPicker: NSViewRepresentable {
    public struct Choice: Equatable {
        public let id: String?
        public let title: String
        public init(id: String?, title: String) { self.id = id; self.title = title }
    }

    private let label: String
    private let choices: [Choice]
    @Binding private var selection: String?
    private let focusRequest: Int
    private let onNext: (() -> Void)?

    public init(_ label: String, choices: [Choice], selection: Binding<String?>,
                focusRequest: Int, onNext: (() -> Void)? = nil) {
        self.label = label; self.choices = choices; self._selection = selection
        self.focusRequest = focusRequest; self.onNext = onNext
    }

    public func makeCoordinator() -> Coordinator { Coordinator(focusRequest: focusRequest) }

    public func makeNSView(context: Context) -> NSPopUpButton {
        let button = MenuPickerButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        button.menu?.delegate = context.coordinator
        button.setAccessibilityLabel(label)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return button
    }

    public func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.selection = $selection
        (button as? MenuPickerButton)?.onNext = onNext
        button.isEnabled = context.environment.isEnabled
        if !coordinator.isTracking {
            if coordinator.choices != choices {
                button.removeAllItems()
                button.addItems(withTitles: choices.map(\.title))
                coordinator.choices = choices
            }
            if let index = choices.firstIndex(where: { $0.id == selection }), button.indexOfSelectedItem != index {
                button.selectItem(at: index)
            }
        }
        guard coordinator.focusRequest != focusRequest else { return }
        coordinator.focusRequest = focusRequest
        let request = focusRequest
        guard let window = button.window else { return }
        let responder = window.firstResponder
        let editor = responder as? NSTextView
        let editorRange = editor?.selectedRange()
        let editorText = editor?.string
        // Explicit person intent, fenced against a newer address/find/editor action before dispatch.
        DispatchQueue.main.async { [weak button, weak window] in
            guard let button, let window, button.window === window, button.isEnabled,
                  coordinator.focusRequest == request, window.firstResponder === responder,
                  editor?.selectedRange() == editorRange, editor?.string == editorText else { return }
            window.makeFirstResponder(button)
        }
    }

    @MainActor public final class Coordinator: NSObject, NSMenuDelegate {
        var choices: [Choice] = []
        var selection: Binding<String?>?
        var focusRequest: Int
        var isTracking = false
        init(focusRequest: Int) { self.focusRequest = focusRequest }
        @objc func choose(_ button: NSPopUpButton) {
            guard choices.indices.contains(button.indexOfSelectedItem) else { return }
            selection?.wrappedValue = choices[button.indexOfSelectedItem].id
        }
        public func menuWillOpen(_ menu: NSMenu) { isTracking = true }
        public func menuDidClose(_ menu: NSMenu) { isTracking = false }
    }
}

@MainActor class MenuPickerButton: NSPopUpButton {
    var onNext: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty, [49, 36, 125, 126].contains(event.keyCode) {
            performClick(nil)
        } else if modifiers.isEmpty, event.keyCode == 48, let onNext {
            onNext()
        } else {
            super.keyDown(with: event)
        }
    }
}
