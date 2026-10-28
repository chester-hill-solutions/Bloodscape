import BaseKit
import SwiftUI

/// Bridges a `KeyChord` (engine- and framework-neutral, `BaseKit`) to SwiftUI's key types.
///
/// This mapping lives in the UI layer on purpose: `KeyChord` is *data* that the agent surface
/// will eventually expose and the shortcut editor will edit, so it must not depend on SwiftUI.
extension KeyChord {
    var keyEquivalent: KeyEquivalent? {
        if key.count == 1, let character = key.first {
            return KeyEquivalent(character)
        }
        switch key {
        case "left": return .leftArrow
        case "right": return .rightArrow
        case "up": return .upArrow
        case "down": return .downArrow
        case "return": return .return
        case "tab": return .tab
        case "space": return .space
        case "escape": return .escape
        case "delete": return .delete
        default: return nil
        }
    }

    var eventModifiers: EventModifiers {
        var result = EventModifiers()
        if modifiers.contains(.command) { result.insert(.command) }
        if modifiers.contains(.shift) { result.insert(.shift) }
        if modifiers.contains(.control) { result.insert(.control) }
        if modifiers.contains(.option) { result.insert(.option) }
        return result
    }
}

/// One command as a button, with its shortcut and availability applied uniformly.
///
/// There is exactly one of these. The menu bar and anything else that renders commands share it,
/// so a command cannot look or behave differently in two places.
struct CommandButton: View {
    let command: Command
    let context: CommandContext
    let perform: (CommandID) -> Void

    var body: some View {
        if let key = command.shortcut?.keyEquivalent {
            button.keyboardShortcut(key, modifiers: command.shortcut?.eventModifiers ?? [])
        } else {
            button
        }
    }

    private var button: some View {
        Button {
            perform(command.id)
        } label: {
            Label(command.title, systemImage: command.symbol)
        }
        // Unimplemented commands are drawn disabled rather than removed: the macOS convention, and
        // it says "this exists, not yet" instead of hiding the roadmap — without offering a click
        // that can only fail.
        .disabled(!command.isEnabled(in: context) || CommandCatalog.isUnimplemented(command.id))
    }
}

/// The menu bar, generated from the registry.
///
/// Nothing here knows any command by name — it is a pure projection. That is the M2 exit
/// criterion (`ROADMAP.md`): adding a command to `CommandCatalog` makes it appear here, in the
/// palette, and (later) as an MCP tool, with no change to this file.
public struct CommandMenuBar: Commands {
    private let registry: CommandRegistry
    private let context: CommandContext
    private let perform: (CommandID) -> Void

    public init(
        registry: CommandRegistry,
        context: CommandContext,
        perform: @escaping (CommandID) -> Void
    ) {
        self.registry = registry
        self.context = context
        self.perform = perform
    }

    public var body: some Commands {
        // Conventional placements, so the menu bar behaves like a Mac app should.
        CommandGroup(after: .appInfo) {
            menu(.application, excluding: ["cmd.preferences", "cmd.quit"])
        }
        CommandGroup(replacing: .appSettings) {
            menu(.application, only: ["cmd.preferences"])
        }
        CommandGroup(replacing: .newItem) {
            menu(.file)
        }
        // Replace SwiftUI's own Undo/Redo rather than adding a second pair.
        //
        // The first build appended ours after the pasteboard group, which left *two* "Undo"
        // items in the Edit menu — and `menu item "Undo"` resolved to SwiftUI's, which drives
        // `NSUndoManager` and therefore did nothing to our model. Verified by clicking it and
        // watching the pane count not change.
        CommandGroup(replacing: .undoRedo) {
            menu(.edit, only: ["cmd.undo", "cmd.redo"])
        }
        CommandGroup(after: .pasteboard) {
            menu(.edit, excluding: ["cmd.undo", "cmd.redo"])
        }

        // Browser-specific menus.
        //
        // The category *list* is written out rather than generated: `ForEach` is ambiguous
        // inside a `CommandsBuilder`, and macOS menus are a fixed structural thing regardless.
        // What matters for M2 is that each menu's *contents* are a pure projection of the
        // registry — nothing below names a command, so adding one needs no change here.
        //
        // Nested into `browserMenus` because `CommandsBuilder` takes at most ten children.
        //
        // Note there is no `CommandGroup(after: .sidebar)`: inserting into SwiftUI's View menu
        // produced a *second* View menu instead. Our categories are named `Page` and `Sidebar`
        // precisely so they cannot collide with SwiftUI's own View/Window menus.
        browserMenus
    }

    @CommandsBuilder
    private var browserMenus: some Commands {
        // A category with nothing implemented is not drawn at all: an empty "Boosts" menu is a
        // promise the product is not keeping, and it costs a person a click to discover that.
        if !registry.menuCommands(in: .page).isEmpty { browserMenu(.page) }
        if !registry.menuCommands(in: .tab).isEmpty { browserMenu(.tab) }
        if !registry.menuCommands(in: .space).isEmpty { browserMenu(.space) }
        if !registry.menuCommands(in: .agent).isEmpty { browserMenu(.agent) }
        if !registry.menuCommands(in: .sidebar).isEmpty { browserMenu(.sidebar) }
        if !registry.menuCommands(in: .library).isEmpty { browserMenu(.library) }
        if !registry.menuCommands(in: .boosts).isEmpty { browserMenu(.boosts) }
        if !registry.menuCommands(in: .profile).isEmpty { browserMenu(.profile) }
    }

    /// One browser menu, containing whatever the registry says belongs to that category.
    @CommandsBuilder
    private func browserMenu(_ category: CommandCategory) -> some Commands {
        CommandMenu(LocalizedStringKey(category.title)) {
            menu(category)
        }
    }


    @ViewBuilder
    private func menu(_ category: CommandCategory) -> some View {
        ForEach(registry.menuCommands(in: category)) { command in
            CommandButton(command: command, context: context, perform: perform)
        }
    }

    @ViewBuilder
    private func menu(_ category: CommandCategory, only ids: [String]) -> some View {
        let wanted = Set(ids.map(CommandID.init))
        ForEach(registry.menuCommands(in: category).filter { wanted.contains($0.id) }) { command in
            CommandButton(command: command, context: context, perform: perform)
        }
    }

    @ViewBuilder
    private func menu(_ category: CommandCategory, excluding ids: [String]) -> some View {
        let unwanted = Set(ids.map(CommandID.init))
        ForEach(registry.menuCommands(in: category).filter { !unwanted.contains($0.id) }) { command in
            CommandButton(command: command, context: context, perform: perform)
        }
    }
}
