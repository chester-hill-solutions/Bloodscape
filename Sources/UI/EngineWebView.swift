import AppKit
import EngineBridge
import SwiftUI

/// Hosts a live ``EngineTab`` inside SwiftUI.
///
/// The tab is created **lazily on `viewDidMoveToWindow`**, never in an initialiser. Windowed
/// Chromium requires its parent view to already be in a window, so this ordering is not a
/// stylistic choice — create a browser any earlier and you get one that never paints. This is
/// the single ordering constraint the whole UI has to respect, and it is why the engine cannot
/// simply hand out ready-made views.
///
/// The factory may return `nil`: not every sidebar item is a web page (easels, documents and
/// shared objects are not), so the host shows a placeholder rather than pretending otherwise.
public struct EngineWebView: NSViewRepresentable {
    public typealias Factory = @MainActor (NSView, CGRect) -> (any EngineTab)?

    private let factory: Factory
    private let onReady: (@MainActor (any EngineTab) -> Void)?

    public init(
        onReady: (@MainActor (any EngineTab) -> Void)? = nil,
        factory: @escaping Factory
    ) {
        self.factory = factory
        self.onReady = onReady
    }

    public func makeNSView(context: Context) -> EngineTabHostView {
        EngineTabHostView(factory: factory, onReady: onReady)
    }

    public func updateNSView(_ nsView: EngineTabHostView, context: Context) {}
}

/// The `NSView` that hosts an engine-created browser.
@MainActor
public final class EngineTabHostView: NSView {
    public typealias Factory = @MainActor (NSView, CGRect) -> (any EngineTab)?

    private let factory: Factory
    private let onReady: (@MainActor (any EngineTab) -> Void)?
    public private(set) var tab: (any EngineTab)?

    public init(
        factory: @escaping Factory,
        onReady: (@MainActor (any EngineTab) -> Void)? = nil
    ) {
        self.factory = factory
        self.onReady = onReady
        super.init(frame: .zero)
        autoresizesSubviews = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, tab == nil else { return }

        guard let created = factory(self, bounds) else {
            installPlaceholder()
            return
        }

        // The engine normally parents its own view into us (CEF does). Only adopt it if it
        // didn't — re-parenting a view the engine already placed would break it.
        let view = created.view
        if view.superview !== self {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }

        tab = created
        onReady?(created)
    }

    public override func layout() {
        super.layout()
        guard let view = tab?.view, view.superview === self else { return }
        if view.frame != bounds { view.frame = bounds }
    }

    private func installPlaceholder() {
        let label = NSTextField(labelWithString: "Nothing to render here yet")
        label.textColor = .tertiaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
}
