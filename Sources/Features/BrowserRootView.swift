import AppKit
import BaseKit
import EngineBridge
import SwiftUI
import UI

/// The product surface: sidebar, omnibox, **n** panes, status bar, ⌘K palette.
///
/// Contains no CEF (`scripts/check-engine-seam.sh` enforces that) and no command names — every
/// command arrives through `BrowserController`, driven by the registry. Every piece of layout comes
/// from the domain model, and since schema v3 it comes from **one** part of it: the sidebar's tiers
/// and the panes on screen both belong to the *active space*. That is what makes switching spaces
/// swap the content rather than only the list.
public struct BrowserRootView: View {
    private let controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        // Built once per render, but the monitor installed below captures the first closure — which is
        // safe because the registry is immutable, and the *context* is read fresh from the controller
        // on every press. A snapshot of the context would freeze "is a split open?" at launch.
        let dispatcher = ShortcutDispatcher(registry: controller.registry)
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if controller.isSidebarVisible {
                        SidebarView(controller: controller)
                            .frame(width: 192)
                        Divider()
                    }
                    VStack(spacing: 0) {
                        if controller.isToolbarVisible {
                            OmniboxBar(controller: controller)
                            Divider()
                        }
                        paneRow
                        // The agent session bar: the mockup's one slim row for everything persistent
                        // about a connected agent, under the pages so it never takes width from them.
                        // Shown only while there is a session or an unanswered request, so a browser
                        // with no agent looks exactly as it did before this surface existed.
                        if controller.hasAgentSessionBarContent {
                            AgentSessionBar(controller: controller)
                        }
                    }
                }
                Divider()
                statusBar
            }

            if controller.isPalettePresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isPalettePresented = false }

                CommandPalette(
                    registry: controller.registry,
                    context: controller.commandContext,
                    onPerform: { controller.perform($0) },
                    onDismiss: { controller.isPalettePresented = false }
                )
                .padding(.top, 56)
            }

            if controller.isHistoryPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isHistoryPresented = false }

                HistoryView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isDownloadsPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isDownloadsPresented = false }

                DownloadsView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isSettingsPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.dismissSettings() }

                SettingsView(controller: controller)
                    .padding(.top, 56)
            }

            if controller.isShortcutsPresented {
                Color.black.opacity(0.12)
                    .ignoresSafeArea()
                    .onTapGesture { controller.isShortcutsPresented = false }

                ShortcutsView(controller: controller)
                    .padding(.top, 56)
            }

            // Drawn **last**, so the find bar sits above every other overlay — which is why Escape
            // closes it before anything else (`dismissTopmostOverlay` checks it first). It is
            // deliberately compact and trailing-aligned rather than a full sheet: a find bar belongs
            // over the *panes*, and covering the page you are searching would defeat it.
            if controller.isFindPresented {
                FindBar(controller: controller)
                    .padding(.top, 56)
                    .padding(.trailing, 16)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        // Escape closes an overlay even though the CEF view holds first responder, which is why
        // SwiftUI's own shortcut never fired. Only consumed while an overlay is open.
        .escapeToDismiss(
            isOverlayPresented: {
                controller.isFindPresented
                    || controller.isPalettePresented || controller.isSettingsPresented
                    || controller.isHistoryPresented || controller.isDownloadsPresented
                    || controller.isShortcutsPresented
            },
            dismiss: { controller.dismissTopmostOverlay() }
        )
        // Clicking into a pane's page has to activate that pane, and the same structural problem
        // applies as for Escape: the CEF view consumes the mouse, so the `.onTapGesture` on the pane
        // (which is still there, and still does nothing for page clicks) never ran. This is a monitor
        // rather than a gesture because the click has to be seen *above* AppKit's dispatch — and unlike
        // Escape it is passed through, because the page must still receive it.
        .activatePaneOnClick { point, window in
            controller.activatePane(at: point, in: window)
        }
        // Takes full screen off this window rather than guarding the keystroke: ⌃⌘F destroys the
        // window and macOS remembers it, so the capability goes — which also covers SwiftUI's own
        // View-menu item, which we cannot edit. See `FullScreenGuard`.
        .background(FullScreenGuard())
        // Every shortcut the menu bar advertises is an AppKit key equivalent, and AppKit hands a
        // modifier-bearing equivalent to the key window's view hierarchy **before** the menu bar — so
        // the page's own `keydown` fired and the command fired too. This claims the app's chords
        // first, above AppKit's dispatch, and performs them itself; every key the app does not claim
        // still reaches the page. See `ShortcutDispatcher`.
        .claimApplicationShortcuts(
            resolve: { event in
                dispatcher.command(for: event, in: controller.commandContext)
            },
            perform: { controller.perform($0) }
        )
    }

    @ViewBuilder
    private var paneRow: some View {
        if controller.panes.isEmpty {
            emptySpace
        } else {
            // The split rule needs the length the content area actually has, and only a
            // `GeometryReader` knows it. The dividers' own thickness is taken out **first**, so the
            // panes' lengths plus the dividers come to exactly this rectangle and the row can never
            // be wider than the window.
            GeometryReader { proxy in
                let isColumn = controller.paneArrangement == .column
                let base = PaneSizing.lengths(
                    for: controller.panes.map(\.share),
                    available: availableLength(of: proxy.size, isColumn: isColumn)
                )
                let lengths = draggedLengths(base: base)

                // One `paneSequence`, two stacks. The chrome around the panes is deliberately
                // identical in both — same zero spacing, same divider, same per-pane view — so
                // switching arrangement moves the boundary and nothing else, and the divider, the
                // ordering and the pane identity cannot drift between a row and a column.
                Group {
                    if isColumn {
                        VStack(spacing: 0) {
                            paneSequence(lengths: lengths, base: base, isColumn: true)
                        }
                    } else {
                        HStack(spacing: 0) {
                            paneSequence(lengths: lengths, base: base, isColumn: false)
                        }
                    }
                }
                // `paneSequence` sums to `proxy.size` except in the degenerate case below, where
                // the minimums together overflow it. Pinning to the top-leading corner and clipping
                // keeps that overflow from being centred — which would spill a *column* over the
                // omnibox and the status bar, both of which must stay reachable.
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .clipped()
            }
        }
    }

    /// The panes in layout order, with a draggable divider between each pair.
    ///
    /// Extracted so the row and the column share **one** sequence: an arrangement that laid its
    /// panes out through a second `ForEach` would be a second place for the divider, the ordering and
    /// the pane identity to drift, which is the whole failure a second code path invites.
    ///
    /// `lengths` is each pane's length *along the split axis*, and `base` is the same array **before**
    /// the dragged divider moved. The divider needs both: the write on drag end is computed from
    /// where the boundary started, and by then `lengths` no longer holds that value.
    @ViewBuilder
    private func paneSequence(lengths: [Double], base: [Double], isColumn: Bool) -> some View {
        ForEach(Array(controller.panes.enumerated()), id: \.element.id) { index, pane in
            if index > 0 {
                PaneDivider(
                    isColumn: isColumn,
                    onChanged: { translation in
                        dividerDrag = DividerDrag(dividerIndex: index, translation: translation)
                    },
                    onEnded: { translation in
                        dividerDrag = nil
                        commitDividerDrag(dividerIndex: index, translation: translation, base: base)
                    }
                )
            }
            // Explicit length along the axis, so a drag can put the boundary where the pointer left
            // it. The cross axis is left alone: the pane fills it, as it always has.
            paneView(pane)
                .frame(
                    width: isColumn ? nil : lengths[index],
                    height: isColumn ? lengths[index] : nil
                )
        }
    }

    /// A divider mid-drag: which one, and how far the pointer has moved along the split axis.
    ///
    /// Held in the **view**, not the model, and that is the drag's whole design. A share is written
    /// once, on drag end, because a drag is one edit and it persists to disk; mutating the model on
    /// every mouse-move would write the workspace file dozens of times per gesture. So what reflows
    /// live is a translation applied to the two panes beside this divider, and the model is touched
    /// only when the gesture finishes.
    private struct DividerDrag {
        /// The index of the pane **after** the divider — it sits between `dividerIndex - 1` and it.
        var dividerIndex: Int
        var translation: Double
    }

    @State private var dividerDrag: DividerDrag?

    /// The length the panes divide: the content area minus the dividers between them.
    private func availableLength(of size: CGSize, isColumn: Bool) -> Double {
        let total = isColumn ? size.height : size.width
        let dividers = Double(max(0, controller.panes.count - 1)) * PaneDivider.thickness
        return max(0, total - dividers)
    }

    /// `base` with the two panes beside the dragged divider resized, clamped to the minimum.
    ///
    /// The pair keeps its **combined** length — only the boundary between them moves — so the panes
    /// on the far side of the divider do not flicker while the near two resize.
    private func draggedLengths(base: [Double]) -> [Double] {
        guard let drag = dividerDrag,
              base.indices.contains(drag.dividerIndex - 1),
              base.indices.contains(drag.dividerIndex)
        else { return base }

        let leading = drag.dividerIndex - 1
        let combined = base[leading] + base[drag.dividerIndex]
        // `nil` means the pair is already too small to hold two minimums, so nothing legal moves.
        guard let boundary = PaneSizing.boundary(
            combined: combined,
            requested: base[leading] + drag.translation
        ) else { return base }

        var lengths = base
        lengths[leading] = boundary
        lengths[drag.dividerIndex] = combined - boundary
        return lengths
    }

    /// Turns where a drag left the boundary into the two weights the model stores, and writes them.
    ///
    /// Weights, not lengths, are what persist: a share is a proportion, so the split survives the
    /// window being resized afterwards. `setPaneShares` ignores a write that changes nothing, so a
    /// drag released where it began leaves the workspace file untouched.
    private func commitDividerDrag(dividerIndex: Int, translation: Double, base: [Double]) {
        guard base.indices.contains(dividerIndex - 1), base.indices.contains(dividerIndex) else { return }
        let leading = dividerIndex - 1
        let combined = base[leading] + base[dividerIndex]
        guard let boundary = PaneSizing.boundary(
            combined: combined,
            requested: base[leading] + translation
        ) else { return }

        let panes = controller.panes
        guard panes.indices.contains(leading), panes.indices.contains(dividerIndex) else { return }
        let weights = PaneSizing.weights(
            splittingLeading: boundary,
            trailing: combined - boundary,
            forLeading: panes[leading].share,
            trailing: panes[dividerIndex].share
        )
        controller.setPaneShares([
            panes[leading].id: weights.leading,
            panes[dividerIndex].id: weights.trailing,
        ])
    }

    /// What a space with nothing open looks like.
    ///
    /// This state is reachable *on purpose* now that spaces are instances: a new space starts with no
    /// panes rather than being handed a tab, and a workspace migrated from v1 (which predates panes
    /// entirely) lands here too. Leaving it blank would make both look broken — the same failure the
    /// blank-tab hint prevents, one level up.
    private var emptySpace: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.on.square.dashed")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.quaternary)
            Text(controller.activeSpace.map { "“\($0.title)” has nothing open" } ?? "No space yet")
                .font(.callout)
                .foregroundStyle(.secondary)
            // Through the command, deliberately — and the reason is the bug this file would otherwise
            // re-introduce: "New Tab" is not only a tab. The command also puts the cursor in the address
            // bar, and a second implementation of the same action is how the two drift. This file used to
            // call `openTab` directly, which made its New Tab button the one that did *not* focus — the
            // §2 lesson ("one registry, many surfaces") arriving as a real defect rather than a rule.
            Button("New Tab") { controller.perform(CommandID("cmd.newTab")) }
                .controlSize(.large)
            Text("A space keeps its own tabs, so nothing here belongs to another one.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// One pane, at the width its mode asks for.
    ///
    /// `contain` is the default and behaves the way every browser does: the page's viewport *is* the
    /// pane. A fixed preset renders the page at that many points whatever the window is doing and
    /// lets the **pane** scroll horizontally, so a 1280 px page can be examined beside a contained
    /// one. Only *horizontal* scrolling moves out here — vertical scrolling stays inside CEF, because
    /// an outer vertical scroll view would fight the page's own.
    /// One pane: a compact identity strip, then the page at the width its mode asks for.
    ///
    /// The strip is the mockup's 28 pt row — title, ownership, origin, and the item's verbs — so the
    /// page does not have to carry a second navigation bar. The width-mode scroll view wraps only
    /// the page, not the strip, so a fixed-width page scrolls under a fixed identity row.
    @ViewBuilder
    private func paneView(_ pane: ContentPane) -> some View {
        VStack(spacing: 0) {
            paneIdentityStrip(pane)
            Divider()

            if let width = pane.widthMode.fixedWidth {
                ScrollView(.horizontal) {
                    paneContent(pane)
                        .frame(width: width)
                        .frame(maxHeight: .infinity)
                }
                .scrollIndicators(.visible)
            } else {
                paneContent(pane)
            }
        }
    }

    /// What this pane is showing, who it belongs to, where it came from, and its verbs.
    private func paneIdentityStrip(_ pane: ContentPane) -> some View {
        let item = controller.item(pane.itemID)
        let isActive = pane.id == controller.activePane?.id
        let profile = controller.workspace
            .spaceContaining(item: pane.itemID)
            .flatMap { controller.workspace.profile($0.profileID) }
        let host = item?.url?.host()

        return HStack(spacing: 6) {
            paneIdentityIcon(item, isActive: isActive)

            Text(item.map { controller.displayTitle(for: $0) } ?? "—")
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)

            if let profile {
                Text(profile.isAgentProfile ? "Agent" : "You")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
            }

            // "Where is the agent working?" answered in the pane itself: a dot while a call is in
            // flight on this tab. The bar names the tab too, but the pane is where a person's eye is.
            if controller.isAgentActive(itemID: pane.itemID) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 6, height: 6)
                    .help("The agent is working on this tab")
                    .accessibilityLabel("Agent working on this tab")
            }

            Spacer(minLength: 4)

            if let host, !host.isEmpty {
                Text(host)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if controller.live(pane.itemID).isLoading {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.55)
            }

            if let item {
                Menu {
                    ItemContextMenu(
                        item: item,
                        tier: { controller.activeSpace?.tier(of: item.id) ?? .unpinned },
                        registry: controller.registry,
                        context: { controller.commandContext }
                    ) { command in
                        controller.perform(command, target: item.id)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("Tab actions")
                .accessibilityLabel("Tab actions")

                // The strip carries the close because a pane has no tab to hover: closing is the one
                // per-pane verb a person reaches for constantly. The last-pane rule still applies —
                // the controller refuses to leave the space with nothing to show.
                Button {
                    controller.perform(CommandID("cmd.archiveTab"), target: item.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close tab")
                .accessibilityLabel("Close \(controller.displayTitle(for: item))")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(isActive ? Color.accentColor.opacity(0.07) : Color.clear)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(isActive ? Color.accentColor : .clear)
                .frame(height: 1.5)
        }
    }

    /// The pane's favicon when the page offered one, with the globe as the fallback — the same rule
    /// the sidebar rows use, so an item does not look like two things in two places.
    @ViewBuilder
    private func paneIdentityIcon(_ item: SidebarItem?, isActive: Bool) -> some View {
        let fallback = Image(systemName: "globe")
            .font(.system(size: 10))
            .foregroundStyle(isActive ? Color.accentColor : .secondary)
            .frame(width: 14)

        if let item, let favicon = controller.live(item.id).faviconURL {
            AsyncImage(url: favicon) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().interpolation(.high).scaledToFit()
                default:
                    fallback
                }
            }
            .frame(width: 14, height: 14)
        } else {
            fallback
        }
    }

    /// Where the selection bar sits, clamped inside the pane: centred on the selection, below it when
    /// there is room and above it when there is not. The clamping is the point — an unclamped bar near
    /// an edge is a bar that is half off-screen at exactly the moment it is needed.
    private func barX(for box: EngineElementHandles.Box, in size: CGSize) -> CGFloat {
        let centre = CGFloat(box.x + box.width / 2)
        return min(max(72, centre), max(72, size.width - 72))
    }

    private func barY(for box: EngineElementHandles.Box, in size: CGSize) -> CGFloat {
        let below = CGFloat(box.y + box.height) + 20
        return below + 20 < size.height ? below : max(20, CGFloat(box.y) - 20)
    }

    private func paneContent(_ pane: ContentPane) -> some View {
        let live = controller.live(pane.itemID)

        // Keyed by item, not just pane: pointing a pane at a different item must rebuild the
        // host so the engine creates (or adopts) that item's browser. Without this the pane
        // would keep rendering the old page.
        return EngineWebView { container, bounds in
            controller.makeTab(for: pane.itemID, in: container, bounds: bounds)
        }
        .id(pane.itemID)
        // A brand-new tab renders `about:blank` — a white rectangle with no affordance of any kind,
        // which is the only state in the app that looks broken while working exactly as designed.
        // Non-interactive, so it can never intercept a click meant for the page.
        .overlay {
            if BrowserController.isBlankAddress(controller.item(pane.itemID)?.url), live.failure == nil {
                emptyPaneHint.allowsHitTesting(false)
            }
        }
        // A failed load previously left CEF's own error page and a small red triangle in the status
        // bar, so the reason was one glance away from where the person was looking. An abort is
        // worded differently on purpose: a refused navigation is a *decision*, not a fault, and it
        // already has its own line in the status bar saying what was blocked.
        .overlay(alignment: .bottom) {
            if let failure = live.failure { failureBanner(failure, itemID: pane.itemID) }
        }
        // The agent cursor (§8): where an acting verb just acted, drawn by us rather than the page. It is
        // **implicit** — recorded by `click`/`type_text`, not requested through a tool — and it **persists**
        // until the agent acts again or the page it marked is replaced: a mark that expires before somebody
        // looks is one nobody sees, which defeats the reason it exists. Non-interactive, so it can never
        // intercept a click meant for the page.
        .overlay {
            if let point = controller.agentCursorPoint(for: pane.itemID) {
                AgentCursorRing()
                    .position(x: point.x, y: point.y)
                    .allowsHitTesting(false)
            }
        }
        // The person's selection, with the non-AI actions. This one **is** hit-testable — the cursor
        // ring above is deliberately not — because it is real UI a person is meant to press.
        .overlay {
            GeometryReader { proxy in
                if let selection = controller.selection, selection.itemID == pane.itemID {
                    SelectionActionBar(
                        isURL: SelectionAction.url(from: selection.text) != nil,
                        copy: { controller.copySelection() },
                        search: { controller.searchSelection() },
                        open: { controller.openSelectedURL() }
                    )
                    .position(
                        x: barX(for: selection.box, in: proxy.size),
                        y: barY(for: selection.box, in: proxy.size)
                    )
                }
            }
        }
        .contentShape(Rectangle())
        // This gesture does **not** catch clicks on the page, and saying so is better than
        // leaving it looking like the mechanism: the CEF view consumes those, so page clicks are
        // handled by `activatePaneOnClick`. What this still covers is the pane's own overlay chrome —
        // the interactive parts of the failure banner — which is not nothing.
        .onTapGesture { controller.activate(pane: pane.id) }
    }

    private var emptyPaneHint: some View {
        VStack(spacing: 8) {
            Image(systemName: "globe")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.quaternary)
            Text("Type an address, or search")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("⌘L puts the cursor in the address bar · ⌘K runs any command")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func failureBanner(_ failure: EngineLoadFailure, itemID: SidebarItemID) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline(for: failure))
                    .font(.callout)
                Text(failure.url)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Button("Try Again") { controller.reload(itemID: itemID) }
                .buttonStyle(.borderless)
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .padding(12)
    }

    /// CEF reports a refused navigation and a broken connection with the same event, so the code is
    /// what separates them. `ERR_ABORTED` means we stopped it or a product policy refused it, which is
    /// not a failure to report as one.
    private func headline(for failure: EngineLoadFailure) -> String {
        if failure.code == -3 || failure.message.localizedCaseInsensitiveContains("ABORTED") {
            return "Stopped or blocked before it loaded"
        }
        return failure.message.isEmpty ? "This page could not be loaded" : failure.message
    }

    /// The boundary between two panes, draggable.
    ///
    /// It spends `thickness` points of *space* and draws a 1 pt line inside, because a hairline is not
    /// grabbable and the two ways to fix that are not equal. An invisible wide overlay on a 1 pt
    /// divider would sit **on top of the neighbouring panes** and swallow page clicks within a few
    /// points of the edge — the same interception ``AgentCursorRing`` refuses with
    /// `allowsHitTesting(false)`. Giving the hit target its own layout instead keeps the visible line
    /// hairline-thin and keeps the panes clear of anything the pointer can catch.
    ///
    /// The drag only reports a **translation**; deciding what it means is the parent's job, because the
    /// parent is the only view that knows the other panes' lengths and the space's arrangement.
    private struct PaneDivider: View {
        /// The grabbable and laid-out size along the split axis. At least 6 pt is the requirement;
        /// this is exactly that rather than more, so the boundary eats as little of the page as it can
        /// while staying a target a person can actually hit.
        static let thickness: Double = 6
        /// The line a person sees — unchanged from the plain `Divider()` this replaced.
        static let visibleThickness: Double = 1

        let isColumn: Bool
        let onChanged: (Double) -> Void
        let onEnded: (Double) -> Void

        var body: some View {
            Rectangle()
                .fill(.separator)
                // The line: 1 pt across the axis, the full length of the other. Then the hit target:
                // `thickness` across, which centres that line rather than resizing it.
                .frame(
                    width: isColumn ? nil : Self.visibleThickness,
                    height: isColumn ? Self.visibleThickness : nil
                )
                .frame(
                    width: isColumn ? nil : Self.thickness,
                    height: isColumn ? Self.thickness : nil
                )
                .contentShape(Rectangle())
                // The pointer reads as a resize, and the direction follows the arrangement: a column's
                // boundary moves up and down. Push/pop is the AppKit cursor idiom; `pop` on the way out
                // is what keeps a divider from leaving the resize cursor stuck over the page.
                .onHover { inside in
                    if inside {
                        (isColumn ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push()
                    } else {
                        NSCursor.pop()
                    }
                }
                .gesture(
                    // A click without a drag is not a resize, so the gesture waits for movement — and
                    // the write on end is a no-op when the boundary did not actually move.
                    // **`.global`, not the default `.local`, and this is a bug fix rather than a preference.**
                    // The live reflow moves *this view*: the leading pane's frame grows by the translation, so
                    // the divider — and with it `.local`'s origin — travels alongside the pointer. The reported
                    // translation is then the pointer's travel *minus the view's own movement*, which converges
                    // to a fixed point at exactly **half** (t = travel - t). Measured against a running window:
                    // a 180 pt pointer drag reported 90, and a 400 pt one reported 200 — while a drag the clamp
                    // refused to move, leaving the view still, reported the full 180. A coordinate space that
                    // does not move removes the feedback instead of halving it.
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { onChanged(translation(of: $0)) }
                        .onEnded { onEnded(translation(of: $0)) }
                )
        }

        /// The movement along the split axis.
        ///
        /// Both axes grow in the direction the panes are laid out (right, then down) and the divider's
        /// leading pane is always the one before it, so one sign serves both arrangements — no
        /// axis-specific flip to get backwards.
        private func translation(of value: DragGesture.Value) -> Double {
            isColumn ? value.translation.height : value.translation.width
        }
    }

    /// The small action bar a selection raises — with **no AI in it**: copy, search, and (only when
    /// the text is an address) open. Three actions, each one a thing a person could have done
    /// themselves; the bar only saves them the trip to the menu. Real UI, so it takes clicks, unlike
    /// the agent cursor ring.
    private struct SelectionActionBar: View {
        let isURL: Bool
        let copy: () -> Void
        let search: () -> Void
        let open: () -> Void

        var body: some View {
            HStack(spacing: 2) {
                item("Copy", "doc.on.doc", copy)
                item("Search", "magnifyingglass", search)
                if isURL { item("Open", "arrow.up.right.square", open) }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }

        private func item(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(spacing: 4) {
                    Image(systemName: symbol).font(.system(size: 10))
                    Text(title).font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
        }
    }

    /// The ring §8 asks for: where the agent just acted, so its actions are *visible*.
    ///
    /// Drawn **implicitly** by `click` and `type_text`, and that is this wave's decision rather than an
    /// omission: an explicit `agent_cursor` tool whose only effect is a ring would be a verb with nothing
    /// an agent could observe, and the implicit draw already satisfies §8's requirement that visibility be
    /// present from the first acting tool.
    ///
    /// It **fades in and then stays** — it used to fade *out* after about a second, and a person watching six
    /// clicks in a row missed every one. A ring that vanishes before it is looked at cannot make an agent's
    /// activity visible; see `BrowserController.agentCursor` for what clears it instead.
    private struct AgentCursorRing: View {
        /// Kept in `@State` rather than driven from the controller, so the fade-in cannot be re-triggered by
        /// an unrelated redraw of the pane.
        @State private var visible = false

        var body: some View {
            ZStack {
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                // A centre dot, and a *persistent* ring is why it is needed: as a bare circle it reads as a
                // control the page drew (a radio button), and the dot is what makes it a pointer.
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 4, height: 4)
            }
            .frame(width: 22, height: 22)
            .opacity(visible ? 1 : 0)
            .onAppear {
                withAnimation(.easeIn(duration: 0.18)) { visible = true }
            }
            .allowsHitTesting(false)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 10) {
            // With the sidebar hidden nothing else on screen names the space — and "which instance am
            // I in?" is exactly the question a person has after hiding it.
            if !controller.isSidebarVisible, let space = controller.activeSpace {
                Text(space.title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Divider().frame(height: 10)
            }

            Circle()
                .fill(controller.panes.contains { controller.live($0.itemID).isLoading } ? .orange : .green)
                .frame(width: 7, height: 7)

            Text(
                controller.panes.isEmpty
                    ? "empty space"
                    : "\(controller.panes.count) pane\(controller.panes.count == 1 ? "" : "s")"
            )
            .foregroundStyle(.secondary)

            // The per-pane titles now live in each pane's identity strip, so this strip names only
            // the active one — the mockup's rule that the bottom bar reports the session, not every
            // tab.
            if let active = controller.activeItem {
                Divider().frame(height: 10)
                Text(controller.displayTitle(for: active))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 260, alignment: .leading)
            }

            if let itemID = controller.activePane?.itemID, controller.live(itemID).isLoading {
                Text("\(Int(controller.live(itemID).progress * 100))%")
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if controller.downloads.activeCount > 0 {
                Button {
                    controller.isDownloadsPresented = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle")
                        Text("\(controller.downloads.activeCount) downloading")
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Downloads in progress")
            }

            if let message = controller.statusMessage {
                Text(message).foregroundStyle(.secondary).lineLimit(1)
            }

            // The tier-2 listener, when it is on. §7 asks for the port to be *visible* rather than
            // silently open: a person should be able to see that an agent can reach this browser
            // without opening a settings panel and remembering where to look.
            if controller.agentStatus.isEnabled {
                Button {
                    controller.isSettingsPresented = true
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(controller.agentStatus.isListening ? .green : .orange)
                            .frame(width: 7, height: 7)
                        Text(
                            controller.agentStatus.sessionCount == 0
                                ? "Agent port \(controller.agentStatus.port)"
                                : "Agent port \(controller.agentStatus.port) · \(controller.agentStatus.sessionCount)"
                        )
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(controller.agentStatus.stateDescription)
            }

            // The status bar used to read "⌘K · engine: cef · 66 commands". The ⌘K half is a genuine
            // discovery hint; the engine name and command count are facts about the build, which
            // belong in an About surface, not in the one strip of chrome the person reads constantly.
            Text("⌘K")
                .foregroundStyle(.tertiary)
                .help("Press ⌘K for the command bar")
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .frame(height: 36)
    }
}
