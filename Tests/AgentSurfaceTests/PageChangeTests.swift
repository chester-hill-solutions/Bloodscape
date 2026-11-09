import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// The change envelope on page actions (FND-2 — DEC-9, DEC-18, DEC-21, DEC-B13).
///
/// The tests run the whole path — catalogue, capture, dispatch, settle, diff, stamp — through a host
/// wired to a fake page, because the interesting failures are exactly the ones a pure diff unit
/// cannot see: a settle loop that reads when it should not, a diff that survives a failed read, an
/// outcome that claims more than was observed. The fake page's `onInput` hook is the fixture's one
/// trick: it runs *inside* `agentClick`, before the host's after-reads, so a click's effect on the
/// "DOM" lands exactly where a real page's synchronous handler would put it.
///
/// The two cases the whitelist exists for are pinned first: `diff:"none"` performs **zero** reads
/// (asserted against the fake's read counter, not the absence of a field), and a click that opens a
/// menu returns the items **with handles** — the WS-J pairing that lets one `run` open a menu and
/// click an item without a second read.
@MainActor
@Suite("The change envelope on page actions")
struct PageChangeTests {

    // MARK: Fixtures

    /// The mutable world one test lives in: a state the host reads through a closure, and one fake
    /// page serving as both the reader and the actor.
    @MainActor
    private final class World {
        let page = FakePage()
        var state: AgentSurfaceState
        let directory: URL
        private var cachedHost: AgentSurfaceHost?

        init() {
            var workspace = Workspace.bootstrap(defaultProfileID: .mint())
            let agentProfile = EngineProfileID.mint()
            workspace.profiles.append(
                Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
            )
            var agentSpace = Space(title: "Agent", profileID: agentProfile)
            agentSpace.append(
                SidebarItem(id: SidebarItemID(rawValue: "si_menu"),
                            content: .tab(TabContent(url: URL(string: "https://a.test/menu")))),
                to: .unpinned
            )
            workspace.windows[0].spaces.append(agentSpace)
            state = AgentSurfaceState(
                workspace: workspace,
                history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
                downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
                activeWindowID: workspace.windows[0].id
            )
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("crab-change-\(UUID().uuidString.prefix(8))")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        /// How a navigation lands in the model for these tests: the host re-reads `state` after the
        /// action, so the "after" it sees is whatever the world holds when the read happens.
        func navigate(to url: URL) {
            for window in state.workspace.windows.indices {
                for space in state.workspace.windows[window].spaces.indices {
                    for index in state.workspace.windows[window].spaces[space].unpinned.indices {
                        let item = state.workspace.windows[window].spaces[space].unpinned[index]
                        if item.id.rawValue == "si_menu", case .tab(var content) = item.content {
                            content.url = url
                            state.workspace.windows[window].spaces[space].unpinned[index].content = .tab(content)
                        }
                    }
                }
            }
        }

        func host() -> AgentSurfaceHost {
            if let cachedHost { return cachedHost }
            let host = AgentSurfaceHost(
                configuration: .init(supportDirectory: directory,
                                     socketPath: directory.appendingPathComponent("agent.sock").path,
                                     waitForCDPPort: false),
                stateProvider: { self.state },
                pageReader: page,
                pageActor: page
            )
            cachedHost = host
            return host
        }

        /// One tool call, off the main thread the way the socket serves it, decoded to the envelope
        /// the wire carries.
        func call(_ tool: String, _ arguments: [String: String]) async throws -> [String: Any] {
            let host = host()
            let reply = try await Task.detached {
                try host.call(tool, arguments: arguments, transport: .stdio, sessionID: "as_change")
            }.value
            return try #require(
                try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
            )
        }
    }

    /// A page whose reads and input the test scripts. `onInput` runs inside `agentClick`, standing
    /// in for the page's own click handler; `neverSettles` makes every read report a moved
    /// generation, which is a page still reacting for the whole settle budget.
    @MainActor
    private final class FakePage: AgentPageReading, AgentPageActing {
        var elements: [EngineElementHandles.Element] = []
        var generation = 0
        private(set) var elementReadCount = 0
        var onInput: (@MainActor () -> Void)?
        var neverSettles = false

        private func snapshot() -> AgentPageElements {
            if neverSettles { generation += 1 }
            elementReadCount += 1
            return AgentPageElements(elements: elements, isTruncated: false, mutationGen: generation)
        }

        func agentPageElements(itemID: SidebarItemID, maxHandles: Int, timeout: Duration) async throws -> AgentPageElements {
            snapshot()
        }
        func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText {
            throw AgentPageReadError.unsupported
        }
        func agentDistilledPage(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDistilledPage {
            throw AgentPageReadError.unsupported
        }
        func agentDOMOutline(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDOMOutline {
            throw AgentPageReadError.unsupported
        }
        func agentPageScreenshot(itemID: SidebarItemID, maxPixelSize: Int, timeout: Duration) async throws -> AgentPageScreenshot {
            throw AgentPageReadError.unsupported
        }

        func agentClick(itemID: SidebarItemID, handle: String, clickCount: Int) async throws -> AgentPageClick {
            onInput?()
            return AgentPageClick(handle: handle, role: "button",
                                  point: EnginePoint(x: 10, y: 20), clickCount: clickCount)
        }
        func agentTypeText(itemID: SidebarItemID, handle: String, text: String) async throws -> AgentPageTyping {
            onInput?()
            return AgentPageTyping(handle: handle, role: "textbox", characterCount: text.count)
        }
        /// The position the fake's document reports after a scroll, and the scroll-into-view result a
        /// test scripts. Both are `nil` by default: "this backend cannot answer" is the honest default.
        var scrollPosition: EngineScrollPosition?
        var scrollIntoViewResult: AgentPageScrollIntoView?
        /// The handles `agentScrollIntoView` was asked about, so a test can prove the caller's handle
        /// reached the action rather than a normalised placeholder.
        private(set) var scrollIntoViewHandles: [String] = []

        /// `scroll` succeeds so the whitelist's *negative* is observable: a verb that is not on the
        /// list must return a result with no envelope, not a failure that hides the question.
        func agentScroll(itemID: SidebarItemID, deltaX: Double, deltaY: Double) async throws -> AgentPageScroll {
            AgentPageScroll(deltaX: deltaX, deltaY: deltaY, position: scrollPosition)
        }
        func agentScrollIntoView(
            itemID: SidebarItemID, handle: String
        ) async throws -> AgentPageScrollIntoView {
            scrollIntoViewHandles.append(handle)
            guard let scrollIntoViewResult else { throw AgentPageActionError.unsupported }
            return scrollIntoViewResult
        }
        func agentClickAt(itemID: SidebarItemID, point: EnginePoint, clickCount: Int) async throws -> AgentPageClick {
            onInput?()
            return AgentPageClick(handle: "", role: "button", point: point, clickCount: clickCount)
        }

        var checkWrite = AgentPageFieldWrite(
            selector: "#consent", tag: "input", type: "checkbox", valueLength: 0,
            events: ["input", "change"], verified: true, reason: nil
        )
        private(set) var checkRequests: [(selector: String, checked: Bool)] = []
        func agentCheck(
            itemID: SidebarItemID, frameID: String?, selector: String,
            checked: Bool, timeout: Duration
        ) async throws -> AgentPageFieldWrite {
            checkRequests.append((selector, checked))
            return checkWrite
        }
    }

    private func element(_ handle: String, _ role: String, _ text: String) -> EngineElementHandles.Element {
        EngineElementHandles.Element(handle: handle, role: role, text: text, box: nil)
    }

    /// The menu fixture: one ⋮ button before, five items after — the I1a `<details>` fixture's
    /// shape, without the HTML.
    private let menuItems = ["Export", "Share", "Rename", "Duplicate", "Delete"]

    private func openedMenuElements() -> [EngineElementHandles.Element] {
        [element("eh_more", "button", "⋮")]
            + menuItems.enumerated().map { element("eh_menu_\($0.offset + 1)", "menuitem", $0.element) }
    }

    private func names(_ entries: [[String: Any]]) -> [String] {
        entries.map { ($0["name"] as? String) ?? "" }
    }

    private func handles(_ entries: [[String: Any]]) -> [String] {
        entries.map { ($0["handle"] as? String) ?? "" }
    }

    // MARK: diff:"none" — the contract that costs nothing

    /// The zero-read contract, asserted the only way it can be lied about: against the reader's own
    /// counter. A `diff:"none"` that quietly performed reads would still omit the `change` field and
    /// pass every payload assertion — the cost would be invisible except here.
    @Test("diff none performs zero page reads and still reports a delivered outcome")
    func diffNonePerformsNoReads() async throws {
        let world = World()
        world.page.elements = [element("eh_more", "button", "⋮")]
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_more", "diff": "none"])

        #expect(world.page.elementReadCount == 0, "diff none must not touch the page reader — not even once")
        #expect(reply["change"] == nil, "no diff was taken, so no change field ships")
        let outcome = try #require(reply["outcome"] as? [String: Any])
        #expect(outcome["delivered"] as? Bool == true, "the input reached the engine; that fact survives without evidence")
        #expect(outcome["changed"] as? Bool == false)
        #expect(outcome["verified"] as? String == "none", "no evidence was requested, so none is claimed")
        let evidence = try #require(outcome["evidence"] as? String)
        #expect(evidence.contains("none"), "the outcome explains itself: 'none' here means not asked, not failed")
    }

    // MARK: The menu case — the WS-J pairing

    /// A click that opens a menu returns the items **with handles**, so a later `run` step can click
    /// one without a second read — the pairing the whole envelope exists for. Also the
    /// stop-condition evidence: an ordinary five-item menu's payload stays under 2 kB.
    @Test("a click that opens a menu returns the items with handles, bounded")
    func menuClickReturnsItemsWithHandles() async throws {
        let world = World()
        world.page.elements = [element("eh_more", "button", "⋮")]
        world.page.onInput = {
            world.page.generation += 1
            world.page.elements = self.openedMenuElements()
        }
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_more"])

        let change = try #require(reply["change"] as? [String: Any])
        let added = try #require(change["added"] as? [[String: Any]])
        #expect(added.count == 5, "five menu items, five entries — not the whole page")
        #expect(names(added) == menuItems, "the items, in document order, by name")
        #expect(handles(added) == (1...5).map { "eh_menu_\($0)" },
                "the handles are the after-read's — fresh, and immediately clickable (the WS-J pairing)")
        #expect(added.allSatisfy { ($0["role"] as? String) == "menuitem" })
        #expect((change["removed"] as? [Any])?.isEmpty == true)

        let counts = try #require(change["counts"] as? [String: Any])
        #expect(counts["added"] as? Int == 5)
        #expect(counts["removed"] as? Int == 0)
        #expect(change["truncated"] as? Bool == false)
        #expect(change["document_changed"] as? Bool == true, "opening the menu was a child-list mutation")
        #expect(change["url_changed"] as? Bool == false)
        #expect(change["title_changed"] as? Bool == false)
        let settledMs = try #require(change["settled_ms"] as? Int)
        #expect(settledMs >= 50, "the settle loop waited one interval before confirming quiet")
        #expect(settledMs <= 1_000, "and it did not run the whole budget for a quiet page")

        let outcome = try #require(reply["outcome"] as? [String: Any])
        #expect(outcome["delivered"] as? Bool == true)
        #expect(outcome["changed"] as? Bool == true)
        #expect(outcome["verified"] as? String == "dom", "a fingerprint read was taken and the page moved")

        #expect(reply["provenance"] as? String == "pageContent")
        #expect((reply["call_id"] as? String)?.isEmpty == false, "every result carries the call's id")

        // The stop-condition evidence: an ordinary menu click's change payload, measured.
        let encoded = try JSONSerialization.data(withJSONObject: change)
        #expect(encoded.count < 2_048,
                "the W0 stop-condition: a median change payload over 2 kB is a stop, not a tuning exercise (this one is \(encoded.count) bytes)")
    }

    /// Closing the menu is the same read with the two snapshots swapped: the items are `removed`,
    /// their handles are the *before*-read's (they name what went away), and nothing is added.
    @Test("a click that closes a menu reports the items as removed")
    func menuCloseReportsRemovals() async throws {
        let world = World()
        world.page.elements = openedMenuElements()
        world.page.onInput = {
            world.page.generation += 1
            world.page.elements = [element("eh_more", "button", "⋮")]
        }
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_more"])

        let change = try #require(reply["change"] as? [String: Any])
        let removed = try #require(change["removed"] as? [[String: Any]])
        #expect(removed.count == 5)
        #expect(names(removed) == menuItems)
        #expect(handles(removed) == (1...5).map { "eh_menu_\($0)" },
                "removed entries carry the before-read's handles — the address of what vanished")
        #expect((change["added"] as? [Any])?.isEmpty == true)
        let counts = try #require(change["counts"] as? [String: Any])
        #expect(counts["removed"] as? Int == 5)
    }

    // MARK: The key — what moves and what does not

    /// A pure reorder moves no key: the ordinal counts *within* a role+text group, so shuffling
    /// distinct elements leaves every key where it was. The mutation generation still moved, which
    /// is the honest split — "the document changed; nothing appeared or vanished".
    @Test("a pure reorder changes no keys and reports document_changed alone")
    func reorderReportsNoAddedOrRemoved() async throws {
        let world = World()
        world.page.elements = [
            element("eh_a", "link", "Alpha"), element("eh_b", "link", "Bravo"), element("eh_c", "link", "Charlie"),
        ]
        world.page.onInput = {
            world.page.generation += 1
            world.page.elements = [
                element("eh_c", "link", "Charlie"), element("eh_a", "link", "Alpha"), element("eh_b", "link", "Bravo"),
            ]
        }
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_a"])

        let change = try #require(reply["change"] as? [String: Any])
        #expect((change["added"] as? [Any])?.isEmpty == true,
                "with within-group ordinals a reorder is not three removals and three additions")
        #expect((change["removed"] as? [Any])?.isEmpty == true)
        #expect(change["document_changed"] as? Bool == true, "moving nodes is a child-list mutation the counter sees")
        let outcome = try #require(reply["outcome"] as? [String: Any])
        #expect(outcome["changed"] as? Bool == true, "the document moved, which is state movement")
        #expect(outcome["verified"] as? String == "dom")
    }

    /// A text change is a key change: the same element (same handle) appears as a removal of its old
    /// name and an addition of its new one. That is the honest rendering of a keyed diff — the
    /// element did not disappear, its *identity under the key* did.
    @Test("a text change is a remove-and-add pair with the same handle")
    func textChangePairsRemovalAndAddition() async throws {
        let world = World()
        world.page.elements = [element("eh_save", "button", "Save")]
        world.page.onInput = {
            world.page.generation += 1
            world.page.elements = [element("eh_save", "button", "Saving…")]
        }
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_save"])

        let change = try #require(reply["change"] as? [String: Any])
        let added = try #require(change["added"] as? [[String: Any]])
        let removed = try #require(change["removed"] as? [[String: Any]])
        #expect(added.count == 1 && removed.count == 1)
        #expect(added[0]["name"] as? String == "Saving…")
        #expect(removed[0]["name"] as? String == "Save")
        #expect(added[0]["handle"] as? String == "eh_save")
        #expect(removed[0]["handle"] as? String == "eh_save",
                "same handle both sides: the element survived; its key did not")
    }

    /// A re-render that mints **fresh handles for identical elements** must not read as a page full
    /// of edits: keys are compared, never handles. This is the pin for the rule the whole diff
    /// stands on — and `document_changed` is what tells the caller its old handles are stale.
    @Test("a re-render with fresh handles reports document_changed and no structural diff")
    func reRenderWithFreshHandlesReportsDocumentChangeOnly() async throws {
        let world = World()
        world.page.elements = [element("eh_old_1", "menuitem", "Export")]
        world.page.onInput = {
            world.page.generation += 1
            world.page.elements = [element("eh_new_1", "menuitem", "Export")]
        }
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_old_1"])

        let change = try #require(reply["change"] as? [String: Any])
        #expect((change["added"] as? [Any])?.isEmpty == true,
                "handles are not keys: identical role+name+ordinal is the same element as far as the diff is concerned")
        #expect((change["removed"] as? [Any])?.isEmpty == true)
        #expect(change["document_changed"] as? Bool == true)
        let note = try #require(reply["note"] as? String)
        #expect(note.contains("stale"), "the note tells the person what document_changed means for their old handles")
    }

    // MARK: The URL — the strongest evidence

    /// A navigation is reported from the model, not the page: the browser's own record of the
    /// address changed, which is stronger than any in-page observation and upgrades `verified` to
    /// `navigation`.
    @Test("an address change upgrades verified to navigation")
    func urlChangeUpgradesVerification() async throws {
        let world = World()
        world.page.elements = [element("eh_link", "link", "Next")]
        world.page.onInput = {
            world.page.generation += 1
            world.navigate(to: URL(string: "https://b.test/after")!)
        }
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_link"])

        let change = try #require(reply["change"] as? [String: Any])
        #expect(change["url_changed"] as? Bool == true)
        #expect(change["title_changed"] as? Bool == true,
                "a tab's model title follows its address when no person rename overrides it")
        let outcome = try #require(reply["outcome"] as? [String: Any])
        #expect(outcome["verified"] as? String == "navigation",
                "a committed navigation is the strongest evidence this slice can observe")
        #expect(outcome["changed"] as? Bool == true)
        let evidence = try #require(outcome["evidence"] as? String)
        #expect(evidence.contains("address"), "the evidence names what moved")
    }

    // MARK: Settle — bounded and reported

    /// A page that is still reacting for the whole budget is reported, not out-lasted: the loop
    /// stops at 400 ms, says so in the evidence, and the diff reflects the last read taken.
    @Test("a page that never settles stops at the budget and says so")
    func neverSettlingPageStopsAtTheBudget() async throws {
        let world = World()
        world.page.elements = [element("eh_more", "button", "⋮")]
        world.page.neverSettles = true
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_more"])

        let change = try #require(reply["change"] as? [String: Any])
        let settledMs = try #require(change["settled_ms"] as? Int)
        #expect(settledMs >= 400, "the budget is the bound: the loop never waits past 400 ms")
        #expect(settledMs <= 2_000, "and it stops after at most one slow read beyond the budget, never forever")
        let outcome = try #require(reply["outcome"] as? [String: Any])
        let evidence = try #require(outcome["evidence"] as? String)
        #expect(evidence.contains("budget"), "an un-settled read is reported as un-settled, never as quiet")
    }

    // MARK: Caps — counts, names, bytes, and the exact fit

    /// Twenty-one additions trip the count cap: twenty entries ship, `counts` reports the true
    /// twenty-one, and `truncated` is `true`.
    @Test("twenty-one additions are capped to twenty and flagged truncated")
    func countCapFlagsTruncation() async throws {
        let world = World()
        world.page.elements = [element("eh_more", "button", "⋮")]
        world.page.onInput = {
            world.page.generation += 1
            world.page.elements = [element("eh_more", "button", "⋮")]
                + (1...21).map { element("eh_row_\($0)", "menuitem", "Row \($0)") }
        }
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_more"])

        let change = try #require(reply["change"] as? [String: Any])
        let added = try #require(change["added"] as? [[String: Any]])
        #expect(added.count == 20, "the array is capped at the contract's twenty")
        let counts = try #require(change["counts"] as? [String: Any])
        #expect(counts["added"] as? Int == 21, "counts reports the truth — a capped list is a known prefix")
        #expect(change["truncated"] as? Bool == true)
    }

    /// **Exact fit is not truncation** — the repo's own rule (`EnginePageTextReportTests`): twenty
    /// additions is precisely the cap, and a caller that read `truncated: true` here would believe
    /// its page had a twenty-first item that does not exist.
    @Test("exactly twenty additions are not truncation")
    func exactFitIsNotTruncation() async throws {
        let world = World()
        world.page.elements = [element("eh_more", "button", "⋮")]
        world.page.onInput = {
            world.page.generation += 1
            world.page.elements = [element("eh_more", "button", "⋮")]
                + (1...20).map { element("eh_row_\($0)", "menuitem", "Row \($0)") }
        }
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_more"])

        let change = try #require(reply["change"] as? [String: Any])
        let added = try #require(change["added"] as? [[String: Any]])
        #expect(added.count == 20)
        let counts = try #require(change["counts"] as? [String: Any])
        #expect(counts["added"] as? Int == 20)
        #expect(change["truncated"] as? Bool == false,
                "an off-by-one here tells every caller its page had more than it did")
    }

    /// The byte cap can bind before the count cap: twenty maximal names plus long handles are more
    /// than 4 kB of JSON. Entries come off until it fits, and the result is still a truthful prefix.
    @Test("the four-kilobyte byte cap cuts entries and stays under it")
    func byteCapBoundsTheWholePayload() async throws {
        let world = World()
        let longHandle = "eh_" + String(repeating: "h", count: 34) + "_"
        let longName = String(repeating: "n", count: 120)
        world.page.elements = [element("eh_more", "button", "⋮")]
        world.page.onInput = {
            world.page.generation += 1
            world.page.elements = [element("eh_more", "button", "⋮")]
                + (1...20).map { element("\(longHandle)\($0)", "menuitem", longName) }
        }
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_more"])

        let change = try #require(reply["change"] as? [String: Any])
        let added = try #require(change["added"] as? [[String: Any]])
        let counts = try #require(change["counts"] as? [String: Any])
        #expect(counts["added"] as? Int == 20, "the true count is unaffected by the byte cut")
        #expect(change["truncated"] as? Bool == true)
        let encoded = try JSONSerialization.data(withJSONObject: change)
        #expect(encoded.count <= 4_096, "the payload that ships is under the cap")
        #expect(added.count < 20, "the byte cap bound before the count cap did, and entries came off")
        #expect(added.first?["name"] as? String == longName,
                "what survives is a prefix of what a person would scan first")
    }

    // MARK: The whitelist's edges

    /// `scroll` acts on a page but is not on the whitelist: a viewport pan moves no node, so an
    /// envelope would be cost without content. Its result carries no `outcome` and no `change` —
    /// observable because the fake makes the call *succeed*.
    @Test("a non-whitelisted page verb carries no envelope")
    func scrollCarriesNoEnvelope() async throws {
        let world = World()
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("scroll", ["tab_id": "si_menu", "delta_y": "10"])

        #expect(reply["outcome"] == nil, "scroll delivers input but verifies nothing and moves no node")
        #expect(reply["change"] == nil)
        #expect(world.page.elementReadCount == 0, "no envelope means no reads, even though a reader is wired")
    }

    /// `FIELD-NOTES-16.md` §3: a delivered wheel event used to be the whole answer. The result now
    /// carries the top document's own offsets, so "sent 800 px" and "the document moved 800 px" are
    /// different facts a caller can see.
    @Test("scroll reports the document's own position after the event")
    func scrollReportsItsPosition() async throws {
        let world = World()
        world.page.scrollPosition = EngineScrollPosition(
            x: 0, y: 1_600, scrollWidth: 1280, scrollHeight: 4_400, viewportWidth: 1280, viewportHeight: 713
        )
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("scroll", ["tab_id": "si_menu", "delta_y": "800"])
        let raw = try #require(reply["data"] as? String)
        let data = try #require(
            try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
        )
        let scroll = try #require(data["scroll"] as? [String: Any])
        #expect(scroll["y"] as? Double == 1_600)
        #expect(scroll["scroll_height"] as? Double == 4_400)
        #expect(scroll["viewport_height"] as? Double == 713)
        #expect(data["delta_y"] as? Double == 800)
    }

    /// A backend with no scroll read must omit the key rather than send zeros: zero is a real
    /// position, and a fabricated one would read as "the document did not move".
    @Test("scroll omits the position when the backend cannot report one")
    func scrollWithoutAPositionOmitsIt() async throws {
        let world = World()
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("scroll", ["tab_id": "si_menu", "delta_y": "10"])
        let raw = try #require(reply["data"] as? String)
        let data = try #require(
            try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
        )
        #expect(data["scroll"] == nil)
        #expect((reply["note"] as? String)?.contains("cannot report a scroll position") == true)
    }

    /// `scroll_into_view` addresses the element rather than a delta: the action's handle reaches the
    /// actor, and the result is page content because the re-derived box and role are the page's own.
    @Test("scroll_into_view reports the re-derived box and the owning document's position")
    func scrollIntoViewReportsTheBox() async throws {
        let world = World()
        world.page.scrollIntoViewResult = AgentPageScrollIntoView(
            handle: "eh_field",
            role: "textbox",
            box: EngineElementHandles.Box(x: 100, y: 240, width: 200, height: 32),
            isInViewport: true,
            frameID: "frame-2",
            position: EngineScrollPosition(
                x: 0, y: 900, scrollWidth: 1000, scrollHeight: 3000, viewportWidth: 1000, viewportHeight: 700
            )
        )
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call(
            "scroll_into_view", ["tab_id": "si_menu", "handle": "eh_field"]
        )
        #expect(world.page.scrollIntoViewHandles == ["eh_field"])
        #expect(reply["provenance"] as? String == "pageContent")
        let raw = try #require(reply["data"] as? String)
        let data = try #require(
            try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
        )
        #expect(data["handle"] as? String == "eh_field")
        #expect(data["role"] as? String == "textbox")
        #expect(data["in_viewport"] as? Bool == true)
        #expect(data["frame_id"] as? String == "frame-2")
        let box = try #require(data["box"] as? [String: Any])
        #expect(box["y"] as? Double == 240)
        let scroll = try #require(data["scroll"] as? [String: Any])
        #expect(scroll["y"] as? Double == 900)
    }

    /// `type_text` shares the click path's envelope (`pageClick` is shared with `press_key` too, per
    /// DEC-18): typing into a field changes the element's reported text, which the keyed diff sees.
    @Test("type_text reports the value change through the shared pageClick path")
    func typeTextCarriesTheEnvelope() async throws {
        let world = World()
        world.page.elements = [element("eh_field", "textbox", "")]
        world.page.onInput = {
            world.page.generation += 1
            world.page.elements = [element("eh_field", "textbox", "hello")]
        }
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call(
            "type_text", ["tab_id": "si_menu", "handle": "eh_field", "text": "hello"]
        )

        let change = try #require(reply["change"] as? [String: Any])
        let added = try #require(change["added"] as? [[String: Any]])
        #expect(names(added) == ["hello"],
                "an input's reported value is its text, so the diff reads the typing back")
        let outcome = try #require(reply["outcome"] as? [String: Any])
        #expect(outcome["verified"] as? String == "dom")
    }

    /// `click_at`'s own payload is app state (where the point went), and an empty diff does not
    /// relabel it — but a diff that names elements quotes the page, and then the whole result is
    /// `pageContent`. Both halves of the provenance rule, in one fixture.
    @Test("click_at carries the envelope and is relabelled only when the diff names elements")
    func clickAtIsWhitelistedAndEscalatesProvenanceOnlyWithContent() async throws {
        let world = World()
        world.page.elements = []
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let quiet = try await world.call("click_at", ["tab_id": "si_menu", "x": "1", "y": "1"])
        #expect(quiet["provenance"] as? String == "appState",
                "an empty diff carries booleans and counts only, and relabels nothing")
        #expect(quiet["outcome"] != nil,
                "click_at is on the whitelist — giving click the envelope but not its point-addressed twin would widen an asymmetry")
        #expect(quiet["change"] != nil)

        world.page.onInput = {
            world.page.generation += 1
            world.page.elements = [element("eh_canvas_item", "button", "Paste here")]
        }
        let moved = try await world.call("click_at", ["tab_id": "si_menu", "x": "1", "y": "1"])
        #expect(moved["provenance"] as? String == "pageContent",
                "the moment the diff names an element, the result quotes the page")
        let change = try #require(moved["change"] as? [String: Any])
        #expect(names(try #require(change["added"] as? [[String: Any]])) == ["Paste here"])
    }

    // MARK: The audit mapping — decided explicitly

    /// A delivered-but-unverified action is audited as `allowed`, not `failed`: the audit's three
    /// values describe the *call's* fate at the boundary, and the evidence level rides on the
    /// result. Recording `verified: none` as `failed` would claim the call failed when it succeeded.
    @Test("a delivered but unverified click audits as allowed")
    func unverifiedClickStillAuditsAsAllowed() async throws {
        let world = World()
        world.page.elements = [element("eh_button", "button", "OK")]
        // No onInput: the click lands and nothing moves — delivered, unverified.
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call("click", ["tab_id": "si_menu", "handle": "eh_button"])

        let outcome = try #require(reply["outcome"] as? [String: Any])
        #expect(outcome["delivered"] as? Bool == true)
        #expect(outcome["changed"] as? Bool == false, "nothing was observed to move")
        #expect(outcome["verified"] as? String == "none", "reads were taken and saw nothing — that is no verification")
        let change = try #require(reply["change"] as? [String: Any])
        #expect((change["added"] as? [Any])?.isEmpty == true)
        #expect((change["removed"] as? [Any])?.isEmpty == true)
        #expect(change["document_changed"] as? Bool == false)
        let evidence = try #require(outcome["evidence"] as? String)
        #expect(evidence.contains("no movement"), "the evidence distinguishes 'nothing moved' from 'nothing asked'")

        let entries = AuditLog.load(from: world.directory.appendingPathComponent("audit.jsonl")).entries
        #expect(entries.count == 1)
        #expect(entries.first?.tool == "click")
        #expect(entries.first?.outcome == .allowed,
                "the envelope's verified level does not rewrite the audit: allowed means the call dispatched")
    }

    /// `FIELD-NOTES-16.md` §4: the boolean is the request and `verified` is the page's answer. Both
    /// ride in the payload, so "asked to check" cannot be mistaken for "is checked".
    @Test("check reports the requested boolean beside the read-back")
    func checkReportsTheBoolean() async throws {
        let world = World()
        defer { try? FileManager.default.removeItem(at: world.directory) }

        let reply = try await world.call(
            "check", ["tab_id": "si_menu", "selector": "#consent", "checked": "true"]
        )

        #expect(world.page.checkRequests.count == 1)
        #expect(world.page.checkRequests.first?.checked == true)
        #expect(reply["provenance"] as? String == "pageContent")
        let raw = try #require(reply["data"] as? String)
        let data = try #require(
            try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
        )
        #expect(data["checked"] as? Bool == true)
        #expect(data["verified"] as? Bool == true)
        #expect(data["verification_scope"] as? String == "element_checked")
        #expect(data["events"] as? [String] == ["input", "change"])
    }
}
