import AppKit
import BaseKit
import SwiftUI
import UI

/// The sidebar: spaces, and their items in three tiers.
///
/// The layout follows the coop mockup: a compact ~192 pt rail with one space header, a row of
/// favourites, the pinned/tabs lists, the external agent's tabs as their own group, a new-tab row,
/// and a small footer (archive, settings, space dots). The model still decides the ordering and
/// grouping — the view does not sort or regroup.
public struct SidebarView: View {
    private let controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            spaceHeader

            if let space = controller.activeSpace {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            favouritesRow(space.topApps)
                            section("Pinned", space.pinned, .pinned)
                            section("Tabs", space.unpinned, .unpinned)
                            agentSection
                            emptyHint(space.isEmpty)
                            newTabRow
                        }
                        .padding(.vertical, 4)
                    }
                    // The scroll position lives here, so the controller only says *when* to bring
                    // the active row into view (`revealRequestToken`). Nothing to scroll to when no
                    // pane is showing a row.
                    .onChange(of: controller.revealRequestToken) { _ in
                        guard let itemID = controller.activePane?.itemID else { return }
                        withAnimation { proxy.scrollTo(itemID, anchor: .center) }
                    }
                }
            } else {
                Spacer()
                Text("No space")
                    .font(.caption)
                    .foregroundStyle(ChromeColors.secondaryText)
                    .frame(maxWidth: .infinity)
                Spacer()
            }

            // The agent surface is pinned, not scrolled with the tabs: it is a place you return to
            // while working, and it must not move when tabs reorder.
            CooperationSection(controller: controller)
            Divider()
            footer
        }
        .background(.regularMaterial)
    }

    // MARK: Space header

    /// The space switcher, in the mockup's one compact row: the app mark, the space name, a chevron.
    ///
    /// This used to be a *label*: the active space's name plus a count of how many existed, with no
    /// way to change space except a keyboard shortcut — and the only interactive space control in the
    /// app created one (and opened a tab with it). So "spaces" read as a sidebar filter rather than
    /// as separate instances. Now it is a menu, and because a space owns its panes it switches the
    /// whole context rather than only the list.
    private var spaceHeader: some View {
        HStack(spacing: 7) {
            // The app mark sits **outside** the `Menu` label: inside it, an `NSImage` renders at its
            // intrinsic size and stretched the header to ~100 pt.
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 18, height: 18)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

            Menu {
                ForEach(controller.window?.spaces ?? []) { space in
                    Button {
                        controller.select(space: space.id)
                    } label: {
                        // A checkmark rather than an absence: the active space has to be *visible* in the
                        // list, or the menu shows where you could go but not where you are.
                        if space.id == controller.activeSpace?.id {
                            Label(space.title, systemImage: "checkmark")
                        } else {
                            Text(space.title)
                        }
                    }
                }
                Divider()
                Button("New Space…") { controller.perform(CommandID("cmd.newSpace")) }
                Button("New Private Space…") { controller.perform(CommandID("cmd.newIncognitoWindow")) }
            } label: {
                HStack(spacing: 4) {
                    Text(controller.activeSpace?.title ?? "—")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(ChromeColors.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("Space: \(controller.activeSpace?.title ?? "—")")
            .accessibilityHint("Switches to another space, or creates one")
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    // MARK: Favourites

    /// The favourite tier as a compact icon row, the way the mockup does it.
    ///
    /// It is still the same `topApps` list — the tier is not a separate model — but a row of icons
    /// keeps four bookmarks from consuming four full rows and leaves the vertical space for the
    /// pinned/tabs lists. A tooltip carries the title a person would otherwise read.
    @ViewBuilder
    private func favouritesRow(_ items: [SidebarItem]) -> some View {
        if !items.isEmpty {
            HStack(spacing: 5) {
                ForEach(items.prefix(5)) { item in
                    Button {
                        controller.select(item: item.id)
                    } label: {
                        SidebarIcon(controller: controller, item: item)
                            .frame(width: 24, height: 24)
                            .background(
                                controller.activePane?.itemID == item.id
                                    ? Color.accentColor.opacity(0.14)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(controller.displayTitle(for: item))
                    .accessibilityLabel(controller.displayTitle(for: item))
                    .contextMenu {
                        contextMenu(for: item, tier: .topApp)
                    }
                }

                if items.count > 5 {
                    Menu {
                        ForEach(items.dropFirst(5)) { item in
                            Button(controller.displayTitle(for: item)) {
                                controller.select(item: item.id)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10))
                            .foregroundStyle(ChromeColors.secondaryText)
                            .frame(width: 18, height: 22)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 2)
        }
    }

    // MARK: Sections

    @ViewBuilder
    private func section(_ title: String, _ items: [SidebarItem], _ tier: SidebarTier) -> some View {
        let folders = controller.activeSpace?.folders(in: tier) ?? []
        let loose = controller.activeSpace?.looseItems(in: tier) ?? items
        if !items.isEmpty || !folders.isEmpty {
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(ChromeColors.secondaryText)
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 3)

            ForEach(folders) { folder in
                folderSection(folder)
            }

            ForEach(loose) { item in
                SidebarRow(controller: controller, item: item, tier: tier)
            }
        }
    }

    private func folderSection(_ folder: SidebarFolder) -> some View {
        let space = controller.activeSpace
        let items = folder.itemIDs.compactMap { space?.item($0) }
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                controller.toggleFolder(folder.id)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: folder.isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(ChromeColors.secondaryText)
                        .frame(width: 8)
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                        .foregroundStyle(ChromeColors.secondaryText)
                    Text(folder.title)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Text("\(items.count)")
                        .font(.system(size: 9))
                        .foregroundStyle(ChromeColors.secondaryText)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Rename Folder…") { controller.beginFolderRename(folder.id) }
                Button("Delete Folder", role: .destructive) { controller.deleteFolder(folder.id) }
            }

            if !folder.isCollapsed {
                ForEach(items) { item in
                    SidebarRow(controller: controller, item: item, tier: folder.tier)
                        .padding(.leading, 10)
                }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for item: SidebarItem, tier: SidebarTier) -> some View {
        ItemContextMenu(
            item: item,
            // Asked at display time so the verbs never go stale (see `ItemContextMenu`).
            tier: { controller.activeSpace?.tier(of: item.id) ?? tier },
            // The one registry and the live context, so a pane verb's availability is the same
            // answer ⌘K gives rather than a second copy of the rule.
            registry: controller.registry,
            context: { controller.commandContext },
            perform: { command in
                // The target travels with the closure, so a menu opened on a background tab acts
                // on *that* tab rather than on whichever pane happens to be active.
                controller.perform(command, target: item.id)
            },
            shareWithPageChat: {
                Task { await controller.sharePage(itemID: item.id) }
            }
        )

        if let space = controller.activeSpace {
            let folders = space.folders(in: tier)
            if !folders.isEmpty {
                Menu("Move to Folder") {
                    ForEach(folders) { folder in
                        Button(folder.title) {
                            controller.move(itemID: item.id, toFolder: folder.id)
                        }
                    }
                }
            }
            if space.folderContaining(item.id) != nil {
                Button("Remove from Folder") {
                    controller.removeFromFolder(item.id)
                }
            }
        }
    }

    // MARK: Agent provenance

    /// The external agent's tabs, as their own provenance group.
    ///
    /// The agent's tabs live in a dedicated space with its own incognito profile (`AGENT-SURFACE.md`
    /// §6), so this is deliberately a **cross-space** list: the point is that a person can see what
    /// the agent has open without the agent's tabs appearing in their own space. Selecting one
    /// switches to the agent's space first — the model will not render an agent tab in the user's
    /// profile, so viewing it *is* going there.
    ///
    /// **Collapsed until a person opens it** (D1/D2). The header is a content-free count — the literal
    /// "AGENT" and a number — and the rows come from `agentSectionItems`, which is empty while the
    /// group is closed. So an agent opening a tab adds no title to the person's screen; only the count
    /// changes. Hidden entirely until the agent opens something, so an unused surface costs no space.
    @ViewBuilder
    private var agentSection: some View {
        if let agentSpaceID = controller.agentSpaceID,
           let agentSpace = controller.workspace.space(agentSpaceID),
           !agentSpace.allItems.isEmpty {
            Button {
                controller.toggleAgentSection()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: controller.isAgentSectionExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(ChromeColors.secondaryText)
                        .frame(width: 8)
                    Text("AGENT")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ChromeColors.secondaryText)
                    Text("\(controller.agentItemCount)")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(ChromeColors.secondaryText)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.top, 12)
                .padding(.bottom, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(controller.agentSectionLabel)
            .accessibilityLabel(controller.agentSectionLabel)

            ForEach(controller.agentSectionItems) { item in
                agentRow(item, spaceID: agentSpaceID)
            }
        }
    }

    /// A row in the agent's group. It uses the accent tint rather than the user's neutral row, and a
    /// dot marks the tab the agent is working on — live while a tool call is **in flight**
    /// (`isAgentActive`), and otherwise where it last acted (`agentLastActedItemID`). Those are two
    /// different facts and both are worth the dot: "it is doing something here now" and "it did something
    /// here". The dot reads the **last-acted** mark rather than the ring, because the ring is confined to
    /// the active agent space (D7) and this dot is the signal that has to survive the person leaving.
    private func agentRow(_ item: SidebarItem, spaceID: SpaceID) -> some View {
        let isLive = controller.agentLastActedItemID == item.id
            || controller.isAgentActive(itemID: item.id)

        return Button {
            // Space first, then item: the item lives in the agent's space, and `select(item:)` edits
            // the *active* space's active pane.
            controller.select(space: spaceID)
            controller.select(item: item.id)
        } label: {
            HStack(spacing: 7) {
                SidebarIcon(controller: controller, item: item, tint: .accentColor)
                    .frame(width: 15, height: 15)

                Text(controller.displayTitle(for: item))
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(ChromeColors.secondaryText)

                Spacer(minLength: 4)

                if isLive {
                    Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Agent tab — opens the agent's space")
        .contextMenu {
            contextMenu(for: item, tier: .unpinned)
        }
    }

    // MARK: Empty

    /// A space with nothing in it still has to say something: an empty rail reads as broken rather
    /// than as new, and the mockup's rail is otherwise dense.
    @ViewBuilder
    private func emptyHint(_ isEmpty: Bool) -> some View {
        if isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("No tabs yet")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ChromeColors.secondaryText)
                Text("⌘T opens one")
                    .font(.system(size: 10))
                    .foregroundStyle(ChromeColors.secondaryText)
            }
            .padding(.horizontal, 10)
            .padding(.top, 14)
        }
    }

    // MARK: New tab + footer

    private var newTabRow: some View {
        Button {
            controller.perform(CommandID("cmd.newTab"))
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .medium))
                Text("New tab")
                    .font(.system(size: 12))
                Spacer(minLength: 0)
            }
            .foregroundStyle(ChromeColors.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .help("New tab in this space")
        .accessibilityLabel("New tab")
    }

    /// The mockup's footer: archive count, settings, and one dot per space.
    ///
    /// The archive now has a list, so the button opens it; restoring the last closed tab remains a
    /// command (⌘⇧T) for the reflex.
    private var footer: some View {
        HStack(spacing: 9) {
            Button {
                controller.isArchivePresented = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "archivebox")
                    if !controller.workspace.archive.isEmpty {
                        Text("\(controller.workspace.archive.count)")
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(controller.workspace.archive.isEmpty)
            .help(controller.workspace.archive.isEmpty ? "Archive is empty" : "View archived tabs")
            .accessibilityLabel("Archive")

            Button {
                controller.perform(CommandID("cmd.preferences"))
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .help("Settings")
            .accessibilityLabel("Settings")

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                ForEach(controller.window?.spaces ?? []) { space in
                    Button {
                        controller.select(space: space.id)
                    } label: {
                        Circle()
                            .fill(
                                space.id == controller.activeSpace?.id
                                    ? Color.accentColor
                                    : Color.secondary.opacity(0.3)
                            )
                            .frame(width: 5, height: 5)
                    }
                    .buttonStyle(.plain)
                    .help(space.title)
                    .accessibilityLabel("Space: \(space.title)")
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(ChromeColors.secondaryText)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }
}

// MARK: - Row

/// One sidebar row, with the mockup's close affordance.
///
/// The close button shows on **hover or when the row is active**, which is Chrome's rule and the
/// one the mockup draws: a row you are not pointing at keeps its loading spinner and its "shown in a
/// pane" dot, and a row you are pointing at trades them for a close control. It is an overlay rather
/// than a button nested in the row's label, because a `Button` inside another `Button`'s label is
/// not reliably hittable.
private struct SidebarRow: View {
    let controller: BrowserController
    let item: SidebarItem
    let tier: SidebarTier

    @State private var hovering = false
    /// Whether a dragged row is currently over this one, so the drop line is drawn.
    @State private var isDropTarget = false

    var body: some View {
        let isShown = controller.panes.contains { $0.itemID == item.id }
        let isActive = controller.activePane?.itemID == item.id
        let showClose = hovering || isActive
        let unread = controller.pageSessionUnreadCount(for: item.id)

        Button {
            controller.select(item: item.id)
        } label: {
            HStack(spacing: 7) {
                PaneDragHandle(spaceID: controller.workspace.spaceContaining(item: item.id)?.id.rawValue ?? "",
                               itemID: item.id.rawValue, title: controller.displayTitle(for: item))
                    .frame(width: 24, height: 24)
                SidebarIcon(controller: controller, item: item)

                Text(controller.displayTitle(for: item))
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(isActive ? .primary : .secondary)

                Spacer(minLength: 4)

                if !showClose {
                    if controller.live(item.id).isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.55)
                    }
                    if isShown {
                        Circle().fill(Color.accentColor.opacity(0.8)).frame(width: 5, height: 5)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
            .background(
                isActive
                    ? Color.accentColor.opacity(0.14)
                    : (hovering ? Color.primary.opacity(0.05) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .help(tier.rawValue)
        // The target `revealRequestToken` scrolls to: `ScrollViewReader` matches on this id, so the
        // reveal command has a specific row to bring into view.
        .id(item.id)
        .onHover { hovering = $0 }
        .overlay {
            PaneDropTarget(accepts: { payload in
                payload.spaceID == controller.activeSpace?.id.rawValue
                    && controller.activeSpace?.item(SidebarItemID(rawValue: payload.itemID)) != nil
                    && payload.itemID != item.id.rawValue
            }, onUpdate: { _, _ in isDropTarget = true }, onExit: { isDropTarget = false },
            onDrop: { payload, _, _ in
                guard let space = controller.activeSpace,
                      payload.spaceID == space.id.rawValue,
                      let targetIndex = space.items(in: tier).firstIndex(where: { $0.id == item.id }) else { return false }
                let sourceID = SidebarItemID(rawValue: payload.itemID)
                let sourceTier = space.tier(of: sourceID)
                let sourceIndex = sourceTier.flatMap { tier in space.items(in: tier).firstIndex(where: { $0.id == sourceID }) }
                let destination = sourceTier == tier && (sourceIndex ?? 0) < targetIndex ? targetIndex + 1 : targetIndex
                return controller.move(itemID: sourceID, to: tier, at: destination)
            })
        }
        .overlay(alignment: .top) {
            if isDropTarget { Rectangle().fill(Color.accentColor).frame(height: 2).allowsHitTesting(false) }
        }
        .onChange(of: PaneDragSession.shared.item) { _, item in if item == nil { isDropTarget = false } }
        // A page's unread answers are the one thing a person must not have to hunt for. The bubble
        // is outside the row button so it can be its own target; hovering reveals Close instead.
        .overlay(alignment: .trailing) {
            if unread > 0 && !showClose {
                Button {
                    controller.openPageChat(for: item.id)
                } label: {
                    Text("\(unread)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 14, minHeight: 14)
                        .padding(.horizontal, 3)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 8)
                .help("Open this page's chat")
                .accessibilityLabel("\(unread) unread answer\(unread == 1 ? "" : "s") for \(controller.displayTitle(for: item))")
            }
        }
        .overlay(alignment: .trailing) {
            if showClose {
                Button {
                    controller.perform(CommandID("cmd.archiveTab"), target: item.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(ChromeColors.secondaryText)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close tab")
                .accessibilityLabel("Close \(controller.displayTitle(for: item))")
                .padding(.trailing, 5)
            }
        }
        .contextMenu {
            ItemContextMenu(
                item: item,
                tier: { controller.activeSpace?.tier(of: item.id) ?? tier },
                registry: controller.registry,
                context: { controller.commandContext },
                perform: { command in
                    controller.perform(command, target: item.id)
                },
                shareWithPageChat: {
                    Task { await controller.sharePage(itemID: item.id) }
                }
            )
        }
        // Reordering is a drag, which a keyboard or VoiceOver user cannot perform — so the same
        // move is offered as two accessibility actions. Cheaper than a second UI, and it is the
        // difference between a reorderable list and one that is only reorderable with a mouse.
        .accessibilityHint("Drag to reorder, or use the Move Up and Move Down actions")
        .accessibilityAction(named: "Move Up") { move(by: -1) }
        .accessibilityAction(named: "Move Down") { move(by: 1) }
    }

    private func move(by delta: Int) {
        guard let space = controller.activeSpace,
              let index = space.items(in: tier).firstIndex(where: { $0.id == item.id })
        else { return }
        let target = index + delta
        guard target >= 0, target < space.items(in: tier).count else { return }
        // Moving down means landing after the next row, so the destination index is one past it —
        // the same convention the drag uses. Moving up lands before the previous row.
        _ = controller.move(itemID: item.id, to: tier, at: delta > 0 ? target + 1 : target)
    }
}

// MARK: - Icon

/// A favicon when the page offered one, otherwise a symbol for the item's kind.
///
/// `AsyncImage` falls back to the symbol while loading *and* on failure, which matters: favicon URLs
/// are frequently dead or blocked, and a row that goes blank on a 404 looks broken. Shared by the
/// list rows and the favourite strip so the two cannot disagree about what an item looks like.
private struct SidebarIcon: View {
    let controller: BrowserController
    let item: SidebarItem
    var tint: Color? = nil

    var body: some View {
        let fallback = Image(systemName: sidebarSymbol(item))
            .foregroundStyle(tint ?? .secondary)

        if let favicon = controller.live(item.id).faviconURL {
            AsyncImage(url: favicon) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().interpolation(.high).scaledToFit()
                default:
                    fallback
                }
            }
            .frame(width: 15, height: 15)
        } else {
            fallback.frame(width: 15, height: 15)
        }
    }
}

private func sidebarSymbol(_ item: SidebarItem) -> String {
    switch item.content {
    case .tab: "globe"
    case .easel: "pencil.and.outline"
    case .document: "doc.text"
    case .sharedObject: "person.2"
    }
}
