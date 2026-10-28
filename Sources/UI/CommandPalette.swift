import BaseKit
import SwiftUI

extension Command {
    /// Explains *why* a command is unavailable, rather than just greying it out — or `nil` when it
    /// can run.
    ///
    /// Public, and extracted from `CommandPalette` (its only home until the tab context menu needed
    /// the same answer), because a second copy of this mapping is exactly how two surfaces start
    /// disagreeing about whether an item is available. ⌘K and the tab's right-click menu now ask this
    /// one function.
    ///
    /// "Not built yet" is a different fact from "not available right now", and the difference matters
    /// to someone searching for a feature: one means stop looking, the other means change what you
    /// are doing. Reporting them identically is why the distinction kept getting lost.
    public func unavailableReason(in context: CommandContext) -> String? {
        if CommandCatalog.isUnimplemented(id) { return "Not built yet" }
        guard !isEnabled(in: context) else { return nil }
        let unmet = requirements.filter { !context.satisfies($0) }
        guard let first = unmet.first else { return "Unavailable" }
        switch first {
        case .activeTab: return "Needs an open tab"
        case .canGoBack: return "Nothing to go back to"
        case .canGoForward: return "Nothing to go forward to"
        case .isLoading: return "Only while loading"
        case .isNotLoading: return "Only when not loading"
        case .archiveNotEmpty: return "Archive is empty"
        case .noEditableTextFocus: return "Typing in a text field"
        case .supportsSplitView: return "Needs a split view"
        case .agentDrivenTab: return "No agent is driving this tab"
        case .canUndo: return "Nothing to undo"
        case .canRedo: return "Nothing to redo"
        }
    }
}

/// The ⌘K palette — a projection of the registry, like the menu bar.
///
/// It shows *matching* commands including disabled ones, greyed with the reason, because a
/// palette that hides commands teaches nothing: a user who types "archive" and sees nothing
/// learns that archiving does not exist, rather than that it needs a selected tab.
public struct CommandPalette: View {
    private let registry: CommandRegistry
    private let context: CommandContext
    private let usage: CommandUsage
    private let onPerform: (CommandID) -> Void
    private let onDismiss: () -> Void

    @State private var query = ""
    @State private var selection = 0
    @State private var didFinish = false
    @FocusState private var isFocused: Bool

    public init(
        registry: CommandRegistry,
        context: CommandContext,
        usage: CommandUsage = .empty,
        onPerform: @escaping (CommandID) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.registry = registry
        self.context = context
        self.usage = usage
        self.onPerform = onPerform
        self.onDismiss = onDismiss
    }

    private var results: [Command] { registry.paletteCommands(matching: query, usage: usage) }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(ChromeColors.secondaryText)
                TextField("Type a command…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($isFocused)
                    .onSubmit { runSelected() }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()

            if results.isEmpty {
                VStack {
                    Spacer()
                    Text("No commands match “\(query)”")
                        .foregroundStyle(ChromeColors.secondaryText)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { command in
                                Button {
                                    run(command)
                                } label: {
                                    row(command, isSelected: results.indices.contains(selection) && results[selection].id == command.id)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!command.isEnabled(in: context))
                                .id(command.id)
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(command.title)
                                .accessibilityHint(command.unavailableReason(in: context) ?? command.summary)
                            }
                        }
                    }
                    .onChange(of: selection) { _, newValue in
                        if results.indices.contains(newValue) {
                            withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(results[newValue].id, anchor: .center) }
                        }
                    }
                }
            }

            Divider()
            footer
        }
        .frame(width: 620, height: 440)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.separator)
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
        .onAppear { isFocused = true }
        .onChange(of: query) { _, _ in selection = 0 }
        // Keyboard handling is deliberately explicit rather than relying on the list's own
        // selection: the palette must work before the user has clicked anything.
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.escape) { onDismiss(); return .handled }
        .onKeyPress(.return) { runSelected(); return .handled }
    }

    private func row(_ command: Command, isSelected: Bool) -> some View {
        let enabled = command.isEnabled(in: context)
        return HStack(spacing: 12) {
            Image(systemName: command.symbol)
                .frame(width: 22)
                .foregroundStyle(enabled ? .primary : .tertiary)

            VStack(alignment: .leading, spacing: 1) {
                Text(command.title)
                    .foregroundStyle(enabled ? .primary : .secondary)
                if let reason = command.unavailableReason(in: context) {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(ChromeColors.secondaryText)
                } else if !command.summary.isEmpty {
                    Text(command.summary)
                        .font(.caption)
                        .foregroundStyle(ChromeColors.secondaryText)
                }
            }

            Spacer()

            Text(command.category.title)
                .font(.caption)
                .foregroundStyle(ChromeColors.secondaryText)

            if let shortcut = command.shortcut {
                Text(shortcut.displayString)
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(ChromeColors.secondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text("↑↓ to navigate · ↩ to run · esc to close")
            Spacer()
            Text("\(results.count) of \(registry.commands.count)")
        }
        .font(.caption)
        .foregroundStyle(ChromeColors.secondaryText)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        selection = (selection + delta + results.count) % results.count
    }

    private func runSelected() {
        guard results.indices.contains(selection) else { return }
        let command = results[selection]
        run(command)
    }

    private func run(_ command: Command) {
        guard !didFinish, command.isEnabled(in: context) else { return }
        didFinish = true
        onDismiss()
        onPerform(command.id)
    }
}
