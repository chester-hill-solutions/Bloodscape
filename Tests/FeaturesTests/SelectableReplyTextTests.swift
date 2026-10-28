import AppKit
import Foundation
import Testing
@testable import UI

@MainActor
@Suite("Native reply passage selection")
struct SelectableReplyTextTests {
    @Test("revision callback uses the exact UTF-16 range around a non-BMP character")
    func nativeSelectionReturnsUTF16Range() {
        let view = ReplySelectionTextView(frame: .zero)
        view.updateText("A 🦀 answer")
        view.setSelectedRange(NSRange(location: 2, length: 2))
        var selected: NSRange?
        view.onRevise = { selected = NSRange(location: $0, length: $1) }
        view.reviseSelectedPassage(nil)
        #expect(selected == NSRange(location: 2, length: 2))
    }

    @Test("empty, overflowing, and split-surrogate ranges cannot request a revision")
    func invalidRangesAreRefused() {
        let text = "A 🦀 answer"
        for range in [NSRange(location: 0, length: 0), NSRange(location: NSNotFound, length: 1),
                      NSRange(location: 1, length: Int.max), NSRange(location: 3, length: 1),
                      NSRange(location: 100, length: 1)] {
            #expect(ReplySelectionTextView.validatedSelection(range, in: text) == nil)
        }
        let view = ReplySelectionTextView(frame: .zero)
        view.updateText(text)
        var calls = 0
        view.onRevise = { _, _ in calls += 1 }
        view.reviseSelectedPassage(nil)
        #expect(calls == 0)
    }

    @Test("equal-text updates preserve the person's selection without invoking an action")
    func updatesKeepSelection() {
        let view = ReplySelectionTextView(frame: .zero)
        let text = "Select this passage for revision."
        view.updateText(text)
        let selected = NSRange(location: 7, length: 12)
        view.setSelectedRange(selected)
        var calls = 0
        view.onRevise = { _, _ in calls += 1 }
        view.updateText(text)
        #expect(view.selectedRange() == selected)
        #expect(calls == 0)
        #expect(view.window == nil, "rendering does not create or focus a window")
    }

    @Test("a changed passage clears a stale selection instead of revising different text")
    func changedPassageNeedsNewSelection() {
        let view = ReplySelectionTextView(frame: .zero)
        view.updateText("The old passage.")
        view.setSelectedRange(NSRange(location: 4, length: 3))
        view.updateText("The new passage.")
        #expect(view.selectedRange().length == 0)
        var calls = 0
        view.onRevise = { _, _ in calls += 1 }
        view.reviseSelectedPassage(nil)
        #expect(calls == 0)
    }

    @Test("a passage untouched by another text change keeps its native selection")
    func unchangedPassageRemainsSelected() {
        let view = ReplySelectionTextView(frame: .zero)
        view.updateText("The selected passage. First ending.")
        let range = NSRange(location: 4, length: 8)
        view.setSelectedRange(range)
        view.updateText("The selected passage. A different ending.")
        #expect(view.selectedRange() == range)
    }
}
