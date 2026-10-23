import BaseKit
import SwiftUI

/// The sidebar: spaces, and their items in three tiers.
///
/// This is the first place M1's domain model becomes visible. The three tiers come straight from
/// `Arc.sdef`'s `location` enum (`topApp | pinned | unpinned`), and the ordering is the model's
/// ordering — the view does not sort or regroup anything.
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
                        LazyVStack(alignment: .leading, spacing: 2) {
                            section("Favourites", space.topApps, .topApp)
                            section("Pinned", space.pinned, .pinned)
                            section("Tabs", space.unpinned, .unpinned)
                        }
                        .padding(.vertical, 6)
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
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }

            Divider()
            footer
        }
        .background(.regularMaterial)
    }

    /// The space switcher.
    ///
    /// This used to be a *label*: the active space's name plus a count of how many existed, with no
    /// way to change space except a keyboard shortcut — and the only interactive space control in the
    /// app created one (and opened a tab with it). So "spaces" read as a sidebar filter rather than
    /// as separate instances. Now it is a menu, and because a space owns its panes it switches the
    /// whole context rather than only the list.
    private var spaceHeader: some View {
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
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.accentColor.opacity(0.7))
                    .frame(width: 8, height: 8)
                Text(controller.activeSpace?.title ?? "—")
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let window = controller.window, window.spaces.count > 1 {
                    Text("\(window.spaces.count) spaces")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        // The label is custom content, so state what this control *is* for anyone not reading the
        // pixels. Measured need: the AX title of this pop-up was the space name alone ("Space 3"),
        // which says where you are but not that it is a control you can change that with.
        .accessibilityLabel("Space: \(controller.activeSpace?.title ?? "—")")
        .accessibilityHint("Switches to another space, or creates one")
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [SidebarItem], _ tier: SidebarTier) -> some View {
        if !items.isEmpty {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 2)

            ForEach(items) { item in
                row(item, tier: tier)
            }
        }
    }

    private func row(_ item: SidebarItem, tier: SidebarTier) -> some View {
        let isShown = controller.panes.contains { $0.itemID == item.id }
        let isActive = controller.activePane?.itemID == item.id

        return Button {
            controller.select(item: item.id)
        } label: {
            HStack(spacing: 8) {
                icon(for: item, isActive: isActive)

                Text(controller.displayTitle(for: item))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(isActive ? .primary : .secondary)

                Spacer(minLength: 4)

                if controller.live(item.id).isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.6)
                }
                if isShown {
                    Circle().fill(Color.accentColor.opacity(0.8)).frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(isActive ? Color.accentColor.opacity(0.14) : .clear)
        }
        .buttonStyle(.plain)
        .help(tier.rawValue)
        // The target `revealRequestToken` scrolls to: `ScrollViewReader` matches on this id, so the
        // reveal command has a specific row to bring into view.
        .id(item.id)
        .contextMenu {
            ItemContextMenu(
                item: item,
                // Asked at display time so the verbs never go stale (see `ItemContextMenu`).
                tier: { controller.activeSpace?.tier(of: item.id) ?? tier },
                // The one registry and the live context, so a pane verb's availability is the same
                // answer ⌘K gives rather than a second copy of the rule.
                registry: controller.registry,
                context: { controller.commandContext }
            ) { command in
                // The target travels with the closure, so a menu opened on a background tab acts
                // on *that* tab rather than on whichever pane happens to be active.
                controller.perform(command, target: item.id)
            }
        }
    }

    /// A favicon when the page offered one, otherwise a symbol for the item's kind.
    ///
    /// `AsyncImage` falls back to the symbol while loading *and* on failure, which matters:
    /// favicon URLs are frequently dead or blocked, and a row that goes blank on a 404 looks
    /// broken.
    @ViewBuilder
    private func icon(for item: SidebarItem, isActive: Bool) -> some View {
        let fallback = Image(systemName: symbol(for: item))
            .foregroundStyle(isActive ? Color.accentColor : .secondary)

        if let favicon = controller.live(item.id).faviconURL {
            AsyncImage(url: favicon) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().interpolation(.high).scaledToFit()
                default:
                    fallback
                }
            }
            .frame(width: 16, height: 16)
        } else {
            fallback.frame(width: 16, height: 16)
        }
    }

    private func symbol(for item: SidebarItem) -> String {
        switch item.content {
        case .tab: "globe"
        case .easel: "pencil.and.outline"
        case .document: "doc.text"
        case .sharedObject: "person.2"
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                controller.perform(CommandID("cmd.newTab"))
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.plain)
            .help("New tab in this space")

            Button {
                controller.perform(CommandID("cmd.newSpace"))
            } label: {
                Image(systemName: "plus.rectangle.portrait")
            }
            .buttonStyle(.plain)
            .help("New space — its own tabs and its own panes")

            Spacer()

            if !controller.workspace.archive.isEmpty {
                Button {
                    controller.perform(CommandID("cmd.reopenClosedTab"))
                } label: {
                    Label("\(controller.workspace.archive.count)", systemImage: "archivebox")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help("Restore the last archived tab")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
