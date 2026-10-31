import AppKit

/// A tab's stable CEF parent. Moving this whole subtree preserves the renderer and its document.
/// CEF can add its native child asynchronously, after the person has moved the tab into a pane.
@MainActor
final class CefTabContainerView: NSView {
    private var isClosing = false
    var windowChanged: (@MainActor (NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowChanged?(window)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
        autoresizesSubviews = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        subview.frame = bounds
        subview.autoresizingMask = [.width, .height]
    }

    /// An empty parent must remain in a window while CEF is still creating its child. The SDK
    /// remembers a pending close and detaches that late native child before closing the browser.
    func beginClosing() {
        isClosing = true
    }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        if isClosing && subviews.count == 1 && subviews.first === subview {
            removeFromSuperview()
        }
    }

    override func layout() {
        super.layout()
        windowChanged?(window)
        for child in subviews where child.frame != bounds { child.frame = bounds }
    }
}
