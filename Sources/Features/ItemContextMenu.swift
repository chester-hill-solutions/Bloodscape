import BaseKit
import SwiftUI

/// The right-click menu for a single sidebar row.
///
/// The pin verb asks `isPinned` **when the menu is displayed**, rather than being handed a
/// `SidebarTier` at render time. That distinction is a bug fix, not a preference: a captured tier
/// produced a stale label. Pin a row through this very menu, re-open it, and the item still
/// offered "Pin Tab"—while correctly *unpinning* it. The action was right and the label was wrong,
/// which is the worst pairing, because it teaches the person not to trust the menu.
///
/// The tier is still the thing being asked about, and it still is not a property of the item
/// (`SidebarItem` deliberately has none — see its doc comment on the two-sources-of-truth trap).
/// A closure just defers the lookup to the moment the answer is shown.
///
/// `perform` carries the target. The menu never talks to the controller itself — it only names a
/// command — and the caller closes over the right-clicked item, so every verb acts on the row that
/// was clicked rather than on whatever happens to be the active pane.
public struct ItemContextMenu: View {
    private let item: SidebarItem
    /// Asked at display time (see the note above), and asked for the whole tier rather than a single
    /// yes/no: two verbs need two different questions — "is it pinned?" and "is it a favourite?" —
    /// and one closure answering both cannot go stale in one of them.
    private let tier: () -> SidebarTier
    private let perform: (CommandID) -> Void

    public init(
        item: SidebarItem,
        tier: @escaping () -> SidebarTier,
        perform: @escaping (CommandID) -> Void
    ) {
        self.item = item
        self.tier = tier
        self.perform = perform
    }

    public var body: some View {
        // The catalogue title is the neutral toggle "Pin/Unpin Tab", which is the right wording in
        // a menu bar that cannot know the state. A context menu can, and a verb that names the one
        // action it will take is easier to scan than one that names both. So the label follows the
        // live tier: an item already pinned can only be moved out of it; a favourite or an
        // unpinned tab is not pinned yet, so it pins.
        Button {
            perform(CommandID("cmd.pinTab"))
        } label: {
            Label(tier() == .pinned ? "Unpin Tab" : "Pin Tab", systemImage: "pin")
        }

        // Favourites was a tier that existed, rendered, persisted — and that nothing could ever put
        // anything into, so the section was permanently empty. Offering the verb is the difference
        // between a dead surface and a feature.
        Button {
            perform(CommandID("cmd.moveToFavourites"))
        } label: {
            Label("Move to Favourites", systemImage: "star")
        }
        .disabled(tier() == .topApp)

        Button {
            perform(CommandID("cmd.archiveTab"))
        } label: {
            Label("Archive Tab", systemImage: "archivebox")
        }

        // Reload is also the way to make a tab that nothing is displaying real: the controller
        // gives it a browser (in its offscreen host) and loads it. Every verb here is addressed by
        // item, so this exercises exactly the path the agent surface will use.
        Button {
            perform(CommandID("cmd.reload"))
        } label: {
            Label("Reload Page", systemImage: "arrow.clockwise")
        }
        .disabled(item.url == nil)

        // Easels, notes and documents have no address, so there is nothing to copy. Disabling is
        // the honest answer — the item stays visible and greyed out, which shows the capability
        // exists but does not apply, where hiding the row would read as an inconsistency.
        Button {
            perform(CommandID("cmd.copyURL"))
        } label: {
            Label("Copy URL", systemImage: "link")
        }
        .disabled(item.url == nil)

        Button {
            perform(CommandID("cmd.copyURLAsMarkdown"))
        } label: {
            Label("Copy URL as Markdown", systemImage: "doc.on.doc")
        }
        .disabled(item.url == nil)

        // Mute is engine state this menu cannot read, so the label is the catalogue's neutral "Mute Tab"
        // rather than a live "Unmute" — unlike the pin verb above, there is nothing here to ask. It is
        // disabled where there is no address, mirroring Reload and the copy verbs: an easel or a document
        // has no engine to mute. The action travels with the same target closure as every row, so it
        // mutes the row that was right-clicked rather than whatever pane happens to be active.
        Button {
            perform(CommandID("cmd.muteTab"))
        } label: {
            Label("Mute Tab", systemImage: "speaker.slash")
        }
        .disabled(item.url == nil)

        Divider()

        Button {
            perform(CommandID("cmd.newTab"))
        } label: {
            Label("New Tab", systemImage: "plus")
        }
    }
}
