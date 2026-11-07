import BaseKit
import EngineBridge
import Foundation
import Testing

/// `#40`: the checks have to be able to fail, or they are commentary.
///
/// These install ``Invariants/handler``, deliberately break the property, and assert the message. The
/// production path leaves the handler nil, where the same message becomes an `assertionFailure` in a
/// debug build and costs nothing in release.
@Suite("Invariants fire on a deliberate violation", .serialized)
struct InvariantsTests {

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [String] = []
        func append(_ message: String) { lock.lock(); messages.append(message); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return messages }
        func contains(_ fragment: String) -> Bool { all.contains { $0.contains(fragment) } }
    }

    private func recording(_ body: () -> Void) -> Recorder {
        let recorder = Recorder()
        Invariants.handler = { recorder.append($0) }
        defer { Invariants.handler = nil }
        body()
        return recorder
    }

    @Test("the same SidebarItemID twice in one space is named")
    func duplicateItemIdentity() {
        var space = Space(title: "Duplicate", profileID: .mint())
        let id = SidebarItemID.mint()
        let item = SidebarItem(id: id, content: .tab(TabContent(url: URL(string: "https://a.example/")!)))

        let recorder = recording {
            space.append(item, to: .unpinned)
            space.append(item, to: .unpinned)
        }
        #expect(recorder.contains("duplicate SidebarItemID \(id.rawValue)"),
                "the message must name the id, not just the fact: \(recorder.all)")
    }

    /// A split showing one tab in two panes is a supported state, not a duplicate: the distinction
    /// this check must keep is between two **sidebar entries** with one id and two **panes** with one
    /// tab. Turning the latter into a violation breaks closing one pane without archiving the tab.
    @Test("two panes showing one tab are allowed")
    func twoPanesMayShowOneTab() {
        var space = Space(title: "Split", profileID: .mint())
        let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://a.example/")!)))
        space.append(item, to: .unpinned)

        let recorder = recording {
            space.addPane(showing: item.id)
            space.addPane(showing: item.id)
        }
        #expect(recorder.all.isEmpty, "a split is not a duplicate: \(recorder.all)")
    }

    @Test("a closed tab with a surviving ownership record is named")
    func ownershipLeak() {
        let id = SidebarItemID.mint()
        let recorder = recording {
            Invariants.checkAuthorityCleared(itemID: id, hasLocal: true, hasShare: false)
        }
        #expect(recorder.contains("closing \(id.rawValue) left ownership"), "\(recorder.all)")
    }

    @Test("a clean close and a unique space say nothing")
    func noFalsePositives() {
        var space = Space(title: "Clean", profileID: .mint())
        let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://a.example/")!)))
        let recorder = recording {
            space.append(item, to: .unpinned)
            space.addPane(showing: item.id)
            Invariants.checkAuthorityCleared(itemID: item.id, hasLocal: false, hasShare: false)
        }
        #expect(recorder.all.isEmpty, "a valid state must not trip the check: \(recorder.all)")
    }
}
