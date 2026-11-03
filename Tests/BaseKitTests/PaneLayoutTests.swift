import EngineBridge
import Foundation
import Testing

@testable import BaseKit

@Suite("Nested pane placement")
struct PaneLayoutTests {
    private let a = PaneID(rawValue: "pn_a")
    private let b = PaneID(rawValue: "pn_b")
    private let c = PaneID(rawValue: "pn_c")

    private func space() -> Space {
        let items = (0..<3).map { SidebarItem(content: .tab(TabContent(url: URL(string: "https://site\($0).example")))) }
        return Space(title: "Work", profileID: .mint(), unpinned: items,
            content: zip([a, b, c], items).map { ContentPane(id: $0.0, itemID: $0.1.id) }, activePaneID: a)
    }

    private func mixed() -> PaneLayout {
        .split(id: "outer", arrangement: .row, fraction: 0.6, first: .pane(a),
            second: .split(id: "inner", arrangement: .column, fraction: 0.4, first: .pane(b), second: .pane(c)))
    }

    @Test("a drop creates one left pane beside two stacked panes without changing pane identities")
    func createsMixedLayout() throws {
        var space = space()
        let original = Dictionary(uniqueKeysWithValues: space.content.map { ($0.id, $0) })
        let moved = space.movePane(c, relativeTo: b, position: .bottom)
        #expect(moved)
        guard case .split(_, .row, _, .pane(a), let right)? = space.effectivePaneLayout else {
            Issue.record("Expected a side-by-side outer group"); return
        }
        guard case .split(_, .column, _, .pane(b), .pane(c)) = right else {
            Issue.record("Expected B above C"); return
        }
        #expect(space.content.allSatisfy { original[$0.id] == $0 })
        #expect(space.activePaneID == a)
    }

    @Test("rotating or resizing the nearest group preserves its ancestor and neighbouring pane")
    func onlyTargetGroupChanges() throws {
        let layout = mixed()
        let rotated = try #require(layout.togglingGroup(containing: c))
        #expect(rotated == .split(id: "outer", arrangement: .row, fraction: 0.6, first: .pane(a),
            second: .split(id: "inner", arrangement: .row, fraction: 0.4, first: .pane(b), second: .pane(c))))
        let resized = try #require(layout.resizing(splitID: "inner", fraction: 0.7))
        #expect(resized == .split(id: "outer", arrangement: .row, fraction: 0.6, first: .pane(a),
            second: .split(id: "inner", arrangement: .column, fraction: 0.7, first: .pane(b), second: .pane(c))))
        #expect(layout.resizing(splitID: "inner", fraction: .nan) == nil)
        #expect(layout.resizing(splitID: "inner", fraction: 1) == nil)
        #expect(layout.resizing(splitID: "missing", fraction: 0.7) == nil)
    }

    @Test("equalize gives each pane equal proportional area in a mixed three-pane layout")
    func equalizeMixedLayout() throws {
        let equalized = try #require(mixed().equalized())
        #expect(equalized == .split(id: "outer", arrangement: .row, fraction: 1.0 / 3.0, first: .pane(a),
            second: .split(id: "inner", arrangement: .column, fraction: 0.5, first: .pane(b), second: .pane(c))))
        #expect(equalized.paneIDs == mixed().paneIDs)
        #expect(equalized.isValid)
    }

    @Test("equalize repairs deeper groups even when the ancestor already has its correct proportion")
    func equalizeNestedGroups() throws {
        let d = PaneID(rawValue: "pn_d")
        let layout = PaneLayout.split(id: "root", arrangement: .column, fraction: 0.75,
            first: mixed(), second: .pane(d))
        let equalized = try #require(layout.equalized())
        #expect(equalized == .split(id: "root", arrangement: .column, fraction: 0.75,
            first: .split(id: "outer", arrangement: .row, fraction: 1.0 / 3.0, first: .pane(a),
                second: .split(id: "inner", arrangement: .column, fraction: 0.5, first: .pane(b), second: .pane(c))),
            second: .pane(d)))
        #expect(equalized.paneIDs == [a, b, c, d])
    }

    @Test("equalize removes old flat share bias without replacing split or pane identities")
    func equalizeFlatShares() throws {
        var space = space()
        space.content[0].share = 0.1
        space.content[1].share = 0.7
        space.content[2].share = 0.2
        let layout = try #require(space.effectivePaneLayout)
        let equalized = try #require(layout.equalized())
        #expect(equalized == .split(id: "legacy_0_3", arrangement: .row, fraction: 1.0 / 3.0,
            first: .pane(a), second: .split(id: "legacy_1_3", arrangement: .row, fraction: 0.5,
                first: .pane(b), second: .pane(c))))
    }

    @Test("single panes and already equal trees produce no equalize edit")
    func equalizeNoOps() throws {
        #expect(PaneLayout.pane(a).equalized() == nil)
        let equalized = try #require(mixed().equalized())
        #expect(equalized.equalized() == nil)
        let nearlyEqual = PaneLayout.split(id: "pair", arrangement: .row, fraction: 0.500_000_1,
            first: .pane(a), second: .pane(b))
        #expect(nearlyEqual.equalized() == nil)
        let invalid = PaneLayout.split(id: "pair", arrangement: .row, fraction: 0,
            first: .pane(a), second: .pane(b))
        #expect(invalid.equalized() == nil)
    }

    @Test("equalize changes placement only, retaining panes, viewports, items and active selection")
    func equalizePreservesPageValues() {
        var space = space()
        space.content[0].widthMode = .wide1280
        let initialized = space.setPaneLayout(mixed())
        #expect(initialized)
        let originalPanes = space.content
        let originalItems = space.allItems
        let changed = space.equalizePanes()
        #expect(changed)
        #expect(space.content == originalPanes)
        #expect(space.allItems == originalItems)
        #expect(space.activePaneID == a)
        #expect(space.arrangement == .row)
    }

    @Test("adjacent panes from different groups can be regrouped for independent rotation")
    func regroupAdjacentNonSiblings() throws {
        let layout = PaneLayout.split(id: "outer", arrangement: .row, fraction: 0.3, first: .pane(a),
            second: .split(id: "inner", arrangement: .row, fraction: 0.5, first: .pane(b), second: .pane(c)))
        let regrouped = try #require(layout.moving(a, relativeTo: b, position: .left))
        guard case .split(_, .row, _, let left, .pane(c)) = regrouped else {
            Issue.record("Expected C outside the regrouped pair"); return
        }
        guard case .split(_, .row, _, .pane(a), .pane(b)) = left else {
            Issue.record("Expected A and B to share their own group"); return
        }
        #expect(regrouped.togglingGroup(containing: a)?.arrangement == .row)
    }

    @Test("direct sibling drops in their existing direction are no-ops and preserve proportions")
    func siblingNoOp() {
        let layout = mixed()
        #expect(layout.moving(c, relativeTo: b, position: .bottom) == nil)
        #expect(layout.moving(a, relativeTo: a, position: .center) == nil)
        #expect(layout.moving(a, relativeTo: .mint(), position: .right) == nil)
    }

    @Test("moving in either direction collapses the empty old group and contains every pane once")
    func moveAndCollapse() throws {
        for position in [PaneDropPosition.left, .right, .top, .bottom] {
            let moved = try #require(mixed().moving(c, relativeTo: a, position: position))
            #expect(moved.isValid)
            #expect(Set(moved.paneIDs) == [a, b, c])
            #expect(moved.paneIDs.count == 3)
            guard case .split(_, .row, _, let left, .pane(b)) = moved else {
                Issue.record("The old B/C split should collapse to B"); continue
            }
            #expect(left.arrangement == position.arrangement)
            #expect(left.paneIDs == (position.isLeading ? [c, a] : [a, c]))
        }
    }

    @Test("centre swaps positions without changing widths, browser references or active selection")
    func centerSwap() throws {
        var space = space()
        space.content[0].widthMode = .wide1280
        let initialized = space.setPaneLayout(mixed())
        #expect(initialized)
        let panes = Dictionary(uniqueKeysWithValues: space.content.map { ($0.id, $0) })
        let moved = space.movePane(c, relativeTo: a, position: .center)
        #expect(moved)
        #expect(space.content.map(\.id) == [c, b, a])
        #expect(space.content.allSatisfy { panes[$0.id] == $0 })
        #expect(space.activePaneID == a)
    }

    @Test("closing a root sibling updates the root compatibility axis and direct content clearing removes placement")
    func removalKeepsRootAxisHonest() {
        var space = space()
        let initialized = space.setPaneLayout(mixed())
        #expect(initialized)
        let removed = space.removePane(a)
        #expect(removed)
        #expect(space.arrangement == .column)
        #expect(space.effectivePaneLayout?.paneIDs == [b, c])
        space.content = []
        #expect(space.paneLayout == nil)
        #expect(space.effectivePaneLayout == nil)
    }

    @Test("constructing with a tree aligns spatial order and the root compatibility axis")
    func initializerAlignsPlacement() {
        let original = space()
        let layout = PaneLayout.split(id: "root", arrangement: .column, fraction: 0.5,
            first: .pane(c), second: .split(id: "child", arrangement: .row, fraction: 0.5, first: .pane(a), second: .pane(b)))
        let changed = Space(title: "Work", profileID: original.profileID, unpinned: original.unpinned,
            content: original.content, activePaneID: a, paneLayout: layout)
        #expect(changed.content.map(\.id) == [c, a, b])
        #expect(changed.arrangement == .column)
        #expect(changed.paneLayout == layout)
    }

    @Test("opening many tabs keeps bounded placement and retains mixed-axis groups")
    func boundedTabGrowth() throws {
        var space = space()
        let initialized = space.setPaneLayout(mixed())
        #expect(initialized)
        for _ in 0..<100 {
            let item = SidebarItem(content: .tab(TabContent(url: nil)))
            space.append(item, to: .unpinned)
            space.addPane(showing: item.id, active: false)
            #expect(try #require(space.effectivePaneLayout).isValid)
        }
        #expect(space.effectivePaneLayout?.paneIDs.count == 103)
        #expect(space.content.first?.id == a)
        #expect(space.content[1].id == b)
        #expect(space.content[2].id == c)
    }

    @Test("a nested layout and every pane viewport survive an actual store round trip")
    func storeRoundTrip() throws {
        var space = space()
        space.content[1].widthMode = .wide1440
        space.content[1].customWidth = 900
        let initialized = space.setPaneLayout(mixed())
        #expect(initialized)
        let workspace = Workspace(profiles: [Profile(id: space.profileID, name: "Default")], windows: [Window(spaces: [space])])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pane-store-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(url: directory.appendingPathComponent("workspace.json"))
        try store.save(workspace)
        #expect(try store.load() == workspace)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any])
        #expect(json["schemaVersion"] as? Int == 7)
    }

    /// A custom width is only worth a schema version if it actually round-trips, and only worth the
    /// optional-if-`decodeIfPresent` treatment if `nil` stays **absent** on disk — a `0` would read
    /// as a zero-width pane the way a `0` share reads as a dragged-away pane.
    @Test("a custom width survives a store round trip, and a pane without one records nothing")
    func customWidthRoundTrip() throws {
        var space = space()
        space.content[0].customWidth = 900
        let workspace = Workspace(profiles: [Profile(id: space.profileID, name: "Default")], windows: [Window(spaces: [space])])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pane-custom-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(url: directory.appendingPathComponent("workspace.json"))
        try store.save(workspace)
        #expect(try store.load() == workspace)
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any])
        let document = try #require(json["document"] as? [String: Any])
        let windows = try #require(document["windows"] as? [[String: Any]])
        let spaces = try #require(windows.first?["spaces"] as? [[String: Any]])
        let panes = try #require(spaces.first?["content"] as? [[String: Any]])
        #expect((panes[0]["customWidth"] as? Double) == 900, "the override a v7 file carried comes back")
        #expect(panes[1]["customWidth"] == nil && !panes[1].keys.contains("customWidth"),
                "a pane on its preset omits the key rather than recording a zero")
    }

    /// The v6 → v7 migration is identity: v6 predates `customWidth`, so every pane loads with no
    /// override and the presets it recorded are untouched. Mirrors `v5MigrationPreservesValues`.
    @Test("a v6 workspace loads with no custom width and its presets untouched")
    func v6MigrationPreservesValues() throws {
        var space = space()
        space.arrangement = .column
        space.content[0].share = 0.3
        space.content[1].widthMode = .wide1024
        space.content[2].widthMode = .wide1440
        let workspace = Workspace(profiles: [Profile(id: space.profileID, name: "Default")], windows: [Window(spaces: [space])])
        let data = try JSONEncoder().encode(StoreEnvelope(schemaVersion: 6, document: workspace))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pane-v6-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = WorkspaceStore(url: directory.appendingPathComponent("workspace.json"))
        try data.write(to: store.url)
        let loaded = try store.load()
        #expect(loaded == workspace)
        let panes = try #require(loaded.windows.first?.activeSpace?.content)
        #expect(panes.allSatisfy { $0.customWidth == nil },
                "no v6 pane carried a custom width, so none gains one — an absent key is the only honest reading")
        #expect(panes.map(\.widthMode) == [.contain, .wide1024, .wide1440],
                "the presets a v6 file recorded are what it loads with")
    }

    @Test("a v5 workspace retains its flat axis, shares, widths and reviewed work when loaded")
    func v5MigrationPreservesValues() throws {
        var space = space()
        space.arrangement = .column
        space.content[0].share = 0.3
        space.content[1].widthMode = .wide1024
        var workspace = Workspace(profiles: [Profile(id: space.profileID, name: "Default")], windows: [Window(spaces: [space])])
        _ = try workspace.submitWork(sessionID: "agent", title: "Keep this result", summary: "Retained through migration")
        let data = try JSONEncoder().encode(StoreEnvelope(schemaVersion: 5, document: workspace))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pane-v5-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = WorkspaceStore(url: directory.appendingPathComponent("workspace.json"))
        try data.write(to: store.url)
        let loaded = try store.load()
        #expect(loaded == workspace)
        #expect(loaded.windows.first?.activeSpace?.paneLayout == nil)
        #expect(loaded.windows.first?.activeSpace?.effectivePaneLayout?.isValid == true)
    }

    @Test("duplicate leaves, duplicate split IDs, invalid fractions and unknown kinds are rejected")
    func invalidTreesAreRejected() throws {
        func leaf(_ id: PaneID) -> [String: Any] { ["kind": "pane", "paneID": ["rawValue": id.rawValue]] }
        func split(_ id: String, fraction: Double = 0.5, first: [String: Any], second: [String: Any]) -> [String: Any] {
            ["kind": "split", "id": id, "arrangement": "row", "fraction": fraction, "first": first, "second": second]
        }
        let cases: [[String: Any]] = [
            split("same", first: leaf(a), second: leaf(a)),
            split("same", first: leaf(a), second: split("same", first: leaf(b), second: leaf(c))),
            split("fraction", fraction: 0, first: leaf(a), second: leaf(b)),
            ["kind": "unknown"]
        ]
        for tree in cases {
            let data = try JSONSerialization.data(withJSONObject: tree)
            #expect(throws: (any Error).self) { try JSONDecoder().decode(PaneLayout.self, from: data) }
        }
    }

    @Test("excessive nesting is rejected while decoding before unbounded recursion")
    func decodeDepthBound() throws {
        var node: [String: Any] = ["kind": "pane", "paneID": ["rawValue": "pn_end"]]
        for index in 0...PaneLayout.maximumDepth {
            node = ["kind": "split", "id": "split_\(index)", "arrangement": "row", "fraction": 0.5,
                "first": ["kind": "pane", "paneID": ["rawValue": "pn_\(index)"]], "second": node]
        }
        let data = try JSONSerialization.data(withJSONObject: node)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PaneLayout.self, from: data) }
    }

    @Test("a broad tree exceeding the node budget is rejected independently of depth")
    func decodeNodeBound() throws {
        var index = 0
        func node(depth: Int) -> [String: Any] {
            index += 1
            let id = index
            guard depth > 0 else { return ["kind": "pane", "paneID": ["rawValue": "pn_\(id)"]] }
            return ["kind": "split", "id": "split_\(id)", "arrangement": "row", "fraction": 0.5,
                "first": node(depth: depth - 1), "second": node(depth: depth - 1)]
        }
        let data = try JSONSerialization.data(withJSONObject: node(depth: 12))
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PaneLayout.self, from: data) }
    }

    @Test("a stored tree cannot reference a pane outside its space or omit a current pane")
    func decodeRejectsMissingLeaves() throws {
        let original = space()
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        json["paneLayout"] = ["kind": "pane", "paneID": ["rawValue": "pn_elsewhere"]]
        let data = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(Space.self, from: data) }
    }
}

@MainActor
@Suite("Pane placement undo")
struct PaneLayoutUndoTests {
    private func workspace() -> (Workspace, SpaceID, [PaneID]) {
        let profile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: profile)
        let spaceID = workspace.windows[0].spaces[0].id
        _ = workspace.openTab(url: URL(string: "https://b.example"), in: spaceID)
        _ = workspace.openTab(url: URL(string: "https://c.example"), in: spaceID)
        let panes = workspace.space(spaceID)!.content.map(\.id)
        workspace.updateSpace(spaceID) { space in
            _ = space.movePane(panes[2], relativeTo: panes[1], position: .bottom)
            space.activePaneID = panes[0]
        }
        return (workspace, spaceID, panes)
    }

    @Test("move undo and redo preserve the exact nested layout and current page values")
    func moveUndoRedo() throws {
        var (workspace, spaceID, panes) = workspace()
        let original = try #require(workspace.space(spaceID))
        let undo = UndoStack()
        #expect(undo.perform(PaneLayoutEdit(spaceID: spaceID,
            action: .move(paneID: panes[2], relativeTo: panes[0], position: .left)), on: &workspace))
        let moved = workspace.space(spaceID)?.paneLayout
        workspace.updateSpace(spaceID) { space in
            let index = space.content.firstIndex { $0.id == panes[0] }!
            space.content[index].widthMode = .wide1440
        }
        #expect(undo.undo(on: &workspace))
        #expect(workspace.space(spaceID)?.paneLayout == original.paneLayout)
        #expect(workspace.space(spaceID)?.content.first?.widthMode == .wide1440)
        #expect(undo.redo(on: &workspace))
        #expect(workspace.space(spaceID)?.paneLayout == moved)
        #expect(workspace.space(spaceID)?.activePaneID == original.activePaneID)
    }

    @Test("placing a hidden same-space tab is undoable without deleting its sidebar item")
    func hiddenTabPlacement() throws {
        var (workspace, spaceID, panes) = workspace()
        let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://hidden.example"))))
        workspace.updateSpace(spaceID) { $0.append(item, to: .unpinned) }
        let original = workspace.space(spaceID)?.paneLayout
        let undo = UndoStack()
        #expect(undo.perform(PaneLayoutEdit(spaceID: spaceID,
            action: .place(itemID: item.id, relativeTo: panes[1], position: .left)), on: &workspace))
        #expect(workspace.space(spaceID)?.content.count == 4)
        #expect(workspace.space(spaceID)?.activePaneID == panes[0])
        #expect(undo.undo(on: &workspace))
        #expect(workspace.space(spaceID)?.paneLayout == original)
        #expect(workspace.space(spaceID)?.content.count == 3)
        #expect(workspace.item(item.id) == item)
        #expect(undo.redo(on: &workspace))
        #expect(workspace.space(spaceID)?.content.count == 4)
    }

    @Test("a no-op or foreign-space pane cannot create an undo entry")
    func invalidMovesDoNothing() {
        var (workspace, spaceID, panes) = workspace()
        let undo = UndoStack()
        #expect(!undo.perform(PaneLayoutEdit(spaceID: spaceID,
            action: .move(paneID: panes[2], relativeTo: panes[1], position: .bottom)), on: &workspace))
        #expect(!undo.perform(PaneLayoutEdit(spaceID: spaceID,
            action: .move(paneID: .mint(), relativeTo: panes[1], position: .left)), on: &workspace))
        #expect(!undo.canUndo)
    }

    @Test("closing and undoing a pane restores its group, proportion, width and active pane")
    func closeRestoresNestedPlacement() throws {
        var (workspace, spaceID, panes) = workspace()
        workspace.updateSpace(spaceID) { space in
            space.content[1].widthMode = .wide1280
            space.content[1].share = 0.4
        }
        let original = try #require(workspace.space(spaceID))
        let undo = UndoStack()
        #expect(undo.perform(ClosePaneEdit(paneID: panes[1]), on: &workspace))
        #expect(undo.undo(on: &workspace))
        #expect(workspace.space(spaceID) == original)
    }

    @Test("clearing and undoing unpinned tabs restores the complete mixed layout")
    func clearRestoresNestedPlacement() throws {
        var (workspace, spaceID, _) = workspace()
        let original = try #require(workspace.space(spaceID))
        let undo = UndoStack()
        #expect(undo.perform(ClearUnpinnedTabsEdit(spaceID: spaceID), on: &workspace))
        #expect(workspace.space(spaceID)?.effectivePaneLayout == nil)
        #expect(undo.undo(on: &workspace))
        #expect(workspace.space(spaceID) == original)
    }

    @Test("undoing a new tab restores the exact previous group tree")
    func newTabUndoRestoresTree() throws {
        var (workspace, spaceID, _) = workspace()
        let original = try #require(workspace.space(spaceID))
        let undo = UndoStack()
        #expect(undo.perform(OpenTabEdit(spaceID: spaceID, url: nil), on: &workspace))
        #expect(undo.undo(on: &workspace))
        #expect(workspace.space(spaceID) == original)
    }

    @Test("undo keeps an unrelated pane and its current browser-backed item")
    func undoRetainsLaterPane() throws {
        var (workspace, spaceID, panes) = workspace()
        let undo = UndoStack()
        #expect(undo.perform(PaneLayoutEdit(spaceID: spaceID,
            action: .move(paneID: panes[2], relativeTo: panes[0], position: .right)), on: &workspace))
        let opened = workspace.openTab(url: URL(string: "https://later.example"), in: spaceID)
        let itemID = try #require(opened)
        let pane = try #require(workspace.space(spaceID)?.content.last)
        #expect(undo.undo(on: &workspace))
        #expect(workspace.item(itemID)?.url?.host() == "later.example")
        #expect(workspace.space(spaceID)?.content.contains(pane) == true)
        #expect(workspace.space(spaceID)?.effectivePaneLayout?.isValid == true)
    }

    @Test("equalize is one named undo step with exact nested proportions restored by undo and redo")
    func equalizeUndoRedo() throws {
        var (workspace, spaceID, panes) = workspace()
        workspace.updateSpace(spaceID) { space in
            guard case .split(let rootID, _, _, _, _)? = space.effectivePaneLayout else { return }
            _ = space.resizePaneSplit(id: rootID, fraction: 0.7)
        }
        let original = try #require(workspace.space(spaceID))
        let undo = UndoStack()
        let changed = undo.perform(PaneLayoutEdit(spaceID: spaceID, action: .equalize), on: &workspace)
        #expect(changed)
        #expect(undo.undoName == "Equalize Panes")
        let equalized = try #require(workspace.space(spaceID)?.paneLayout)
        #expect(equalized != original.paneLayout)
        workspace.updateSpace(spaceID) { space in
            let index = space.content.firstIndex { $0.id == panes[0] }!
            space.content[index].widthMode = .wide1440
            space.unpinned[0].customTitle = "Title changed after equalizing"
            if case .tab(var tab) = space.unpinned[0].content {
                tab.engineTabID = .mint()
                space.unpinned[0].content = .tab(tab)
            }
        }
        let currentItems = workspace.space(spaceID)?.allItems
        let undone = undo.undo(on: &workspace)
        #expect(undone)
        #expect(!undo.canUndo)
        #expect(workspace.space(spaceID)?.paneLayout == original.paneLayout)
        #expect(workspace.space(spaceID)?.content.first?.widthMode == .wide1440)
        #expect(workspace.space(spaceID)?.allItems == currentItems)
        let redone = undo.redo(on: &workspace)
        #expect(redone)
        #expect(workspace.space(spaceID)?.paneLayout == equalized)
        #expect(workspace.space(spaceID)?.allItems == currentItems)
        #expect(workspace.space(spaceID)?.activePaneID == original.activePaneID)
    }

    @Test("equalize undo retains an unrelated later pane and its current item")
    func equalizeUndoRetainsLaterPane() throws {
        var (workspace, spaceID, _) = workspace()
        workspace.updateSpace(spaceID) { space in
            guard case .split(let rootID, _, _, _, _)? = space.effectivePaneLayout else { return }
            _ = space.resizePaneSplit(id: rootID, fraction: 0.7)
        }
        let originalLayout = workspace.space(spaceID)?.paneLayout
        let undo = UndoStack()
        let changed = undo.perform(PaneLayoutEdit(spaceID: spaceID, action: .equalize), on: &workspace)
        #expect(changed)
        let equalizedLayout = workspace.space(spaceID)?.paneLayout
        let opened = workspace.openTab(url: URL(string: "https://later.example"), in: spaceID, activate: false)
        let itemID = try #require(opened)
        let laterPane = try #require(workspace.space(spaceID)?.content.last)
        let undone = undo.undo(on: &workspace)
        #expect(undone)
        #expect(workspace.space(spaceID)?.effectivePaneLayout?.removing(laterPane.id) == originalLayout)
        #expect(workspace.space(spaceID)?.content.contains(laterPane) == true)
        #expect(workspace.item(itemID)?.url?.host() == "later.example")
        let redone = undo.redo(on: &workspace)
        #expect(redone)
        #expect(workspace.space(spaceID)?.effectivePaneLayout?.removing(laterPane.id) == equalizedLayout)
        #expect(workspace.space(spaceID)?.content.contains(laterPane) == true)
    }

    @Test("equalize no-ops leave the undo stack and persisted placement untouched")
    func equalizeNoOpHasNoUndoEntry() throws {
        var (workspace, spaceID, _) = workspace()
        let original = try #require(workspace.space(spaceID))
        let undo = UndoStack()
        let changed = undo.perform(PaneLayoutEdit(spaceID: spaceID, action: .equalize), on: &workspace)
        #expect(!changed)
        #expect(!undo.canUndo)
        #expect(workspace.space(spaceID) == original)
    }
}
