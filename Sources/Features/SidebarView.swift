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
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        section("Favourites", space.topApps, .topApp)
                        section("Pinned", space.pinned, .pinned)
                        section("Tabs", space.unpinned, .unpinned)
                    }
                    .padding(.vertical, 6)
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

    private var spaceHeader: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.accentColor.opacity(0.7))
                .frame(width: 8, height: 8)
            Text(controller.activeSpace?.title ?? "—")
                .font(.headline)
                .lineLimit(1)
            Spacer()
            if let window = controller.window, window.spaces.count > 1 {
                Text("\(window.spaces.count) spaces")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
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
        .contextMenu {
            ItemContextMenu(
                item: item,
                // Asked at display time so the verbs never go stale (see `ItemContextMenu`).
                tier: { controller.activeSpace?.tier(of: item.id) ?? tier }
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

            Button {
                controller.perform(CommandID("cmd.newSpace"))
            } label: {
                Image(systemName: "plus.rectangle.portrait")
            }
            .buttonStyle(.plain)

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
