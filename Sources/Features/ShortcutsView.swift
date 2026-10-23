import BaseKit
import SwiftUI

/// The keyboard-shortcut cheat-sheet — an overlay, like history and settings, because a browser that
/// opens a *window* to show its own key bindings is heavier than the task deserves.
///
/// It renders `CommandCatalog.shortcutSheet` and contributes nothing of its own: no grouping, no
/// filtering, no ordering. That restraint is the whole point. The day this view starts deciding which
/// keys to show is the day it can disagree with the bindings, and a cheat-sheet that lies about a key
/// is the artefact this branch spent four commits deleting.
public struct ShortcutsView: View {
    @Bindable var controller: BrowserController

    public init(controller: BrowserController) {
        self.controller = controller
    }

    /// Derived from the catalogue on each render; see `ShortcutSheet` for why it is generated rather
    /// than written down.
    private var sheet: ShortcutSheet { CommandCatalog.shortcutSheet }

    public var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            if sheet.groups.isEmpty {
                Text("No shortcuts yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sheet.groups) { group in
                            groupView(group)
                        }
                    }
                }
            }

            Divider()
            footer
        }
        .frame(width: 620, height: 520)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard").foregroundStyle(.secondary)
            Text("Keyboard Shortcuts").font(.system(size: 16, weight: .medium))
            Spacer()
            // Says why the sheet can be trusted, in the one place a person is looking at it — the
            // caption is the "cannot drift" promise made visible, not decoration.
            Text("Generated from the command catalogue")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// One category, in the sidebar's typography: a small uppercase heading over its rows, so the
    /// sheet reads as the same product rather than as a system cheat-sheet.
    private func groupView(_ group: ShortcutSheet.Group) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(group.title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 4)

            ForEach(group.rows) { row in
                rowView(row)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rowView(_ row: ShortcutSheet.Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                if !row.summary.isEmpty {
                    Text(row.summary)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 12)
            // The key badge is the ⌘K palette's, so a chord looks the same wherever it is drawn.
            Text(row.shortcut)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private var footer: some View {
        HStack {
            Text("\(sheet.rows.count) shortcut\(sheet.rows.count == 1 ? "" : "s")")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Done") { controller.isShortcutsPresented = false }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
