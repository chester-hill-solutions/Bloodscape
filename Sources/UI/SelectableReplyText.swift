import AppKit
import BaseKit
import Foundation
import SwiftUI

/// Read-only reply text with native selection and a person-invoked passage revision command.
@MainActor
public struct SelectableReplyText: NSViewRepresentable {
    public typealias RevisionAction = @MainActor (_ startUTF16: Int, _ lengthUTF16: Int) -> Void
    private let text: String
    private let onRevise: RevisionAction

    public init(text: String, onRevise: @escaping RevisionAction) {
        self.text = text
        self.onRevise = onRevise
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let reply = ReplySelectionTextView(frame: .zero)
        reply.isEditable = false
        reply.isSelectable = true
        reply.isRichText = false
        reply.importsGraphics = false
        reply.drawsBackground = false
        reply.font = .systemFont(ofSize: NSFont.systemFontSize)
        reply.textColor = .labelColor
        reply.isVerticallyResizable = true
        reply.isHorizontallyResizable = false
        reply.minSize = .zero
        reply.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        reply.autoresizingMask = [.width]
        reply.textContainerInset = NSSize(width: 0, height: 4)
        reply.textContainer?.lineFragmentPadding = 0
        reply.textContainer?.widthTracksTextView = true
        reply.setAccessibilityLabel("Agent reply. Select a passage and choose Revise selected passage.")
        reply.onRevise = onRevise
        reply.updateText(text)
        scroll.documentView = reply
        return scroll
    }

    public func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let reply = scroll.documentView as? ReplySelectionTextView else { return }
        reply.onRevise = onRevise
        // Updating the callback must not collapse selection or move the scroll position.
        guard reply.string != text else { return }
        let position = scroll.contentView.bounds.origin
        reply.updateText(text)
        scroll.contentView.scroll(to: position)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let reply = scroll.documentView as? ReplySelectionTextView,
              let container = reply.textContainer, let layout = reply.layoutManager else { return nil }
        let width = max(1, proposal.width ?? 320)
        let contentWidth = max(1, width - 15)
        if reply.frame.width != contentWidth { reply.setFrameSize(NSSize(width: contentWidth, height: reply.frame.height)) }
        container.containerSize = NSSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = layout.usedRect(for: container).height + reply.textContainerInset.height * 2
        let documentHeight = max(44, height)
        if reply.frame.height != documentHeight { reply.setFrameSize(NSSize(width: contentWidth, height: documentHeight)) }
        return CGSize(width: width, height: min(240, max(44, height)))
    }
}

@MainActor
final class ReplySelectionTextView: NSTextView {
    var onRevise: SelectableReplyText.RevisionAction?

    static func validatedSelection(_ range: NSRange, in text: String) -> NSRange? {
        guard PersonTurnRevision.range(in: text, startUTF16: range.location, lengthUTF16: range.length) != nil else { return nil }
        return range
    }

    func updateText(_ text: String) {
        guard string != text else { return }
        let previous = selectedRange()
        let selected = Self.validatedSelection(previous, in: string).map { (string as NSString).substring(with: $0) }
        let stillSelected = Self.validatedSelection(previous, in: text).map { (text as NSString).substring(with: $0) }
        string = text
        // Preserve an unchanged passage. A changed passage needs a new person selection.
        if let selected, selected == stillSelected { setSelectedRange(previous) }
        else { setSelectedRange(NSRange(location: 0, length: 0)) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard Self.validatedSelection(selectedRange(), in: string) != nil else { return menu }
        let revise = NSMenuItem(title: "Revise selected passage", action: #selector(reviseSelectedPassage(_:)), keyEquivalent: "")
        revise.target = self
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(revise, at: 0)
        return menu
    }

    @objc func reviseSelectedPassage(_ sender: Any?) {
        guard let range = Self.validatedSelection(selectedRange(), in: string) else { return }
        onRevise?(range.location, range.length)
    }
}
