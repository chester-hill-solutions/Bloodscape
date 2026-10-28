import AppKit
import Testing

@testable import CefEngine

@MainActor
@Suite("A tab keeps its native subtree when revealed")
struct CefTabContainerViewTests {
    @Test("moving one tab preserves its renderer, document state and sibling background tab")
    func reparentKeepsSubtree() {
        let background = NSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
        let pane = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let tab = CefTabContainerView(frame: background.bounds)
        let sibling = CefTabContainerView(frame: background.bounds)
        let field = NSTextField(string: "agent prepared café 🦀")
        background.addSubview(tab)
        background.addSubview(sibling)
        tab.addSubview(field)

        tab.frame = pane.bounds
        pane.addSubview(tab)
        tab.layoutSubtreeIfNeeded()

        #expect(tab.superview === pane)
        #expect(field.superview === tab)
        #expect(field.stringValue == "agent prepared café 🦀")
        #expect(field.frame == tab.bounds)
        #expect(sibling.superview === background)
    }

    @Test("a native child arriving after reveal adopts the current pane size")
    func pendingNativeChildUsesRevealedHost() {
        let background = NSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768))
        let pane = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let tab = CefTabContainerView(frame: background.bounds)
        background.addSubview(tab)
        tab.frame = pane.bounds
        pane.addSubview(tab)

        let lateRenderer = NSView(frame: background.bounds)
        tab.addSubview(lateRenderer)

        #expect(tab.superview === pane)
        #expect(lateRenderer.superview === tab)
        #expect(lateRenderer.frame == pane.bounds)
        #expect(lateRenderer.autoresizingMask.contains(.width))
        #expect(lateRenderer.autoresizingMask.contains(.height))
    }

    @Test("closing a pending tab retains its parent until the late native child detaches")
    func pendingCloseRetainsParentUntilNativeTeardown() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let tab = CefTabContainerView(frame: host.bounds)
        host.addSubview(tab)

        tab.beginClosing()
        #expect(tab.superview === host)

        let lateRenderer = NSView(frame: .zero)
        tab.addSubview(lateRenderer)
        #expect(tab.superview === host)
        #expect(lateRenderer.superview === tab)

        lateRenderer.removeFromSuperview()
        #expect(tab.superview == nil)
        #expect(lateRenderer.superview == nil)
    }
}
