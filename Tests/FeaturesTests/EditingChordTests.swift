import BaseKit
import Testing
import UI

/// Where the app's undo stands aside for a text field — the rule that the menu bar, the ⌘K palette and the
/// shortcut monitor all read from one place.
///
/// This exists because the rule was once only half real: `CommandContext.hasEditableTextFocus` was hardcoded
/// `false` in the controller, so `noEditableTextFocus` could not be expressed at all and ⌘Z in the address bar
/// ran the app's undo instead of the field's. Both halves are pinned here, because a *reason* nobody can reach
/// is the same kind of lie as a requirement nobody can meet.
@Suite("An editing chord and a focused text field")
struct EditingChordTests {
    private let registry = CommandCatalog.registry

    @Test("undo and redo declare that they stand aside while a text field is focused")
    func theEditingCommandsDeclareTheRequirement() throws {
        for id in [CommandID("cmd.undo"), CommandID("cmd.redo")] {
            let command = try #require(registry.command(id))
            #expect(
                command.requirements.contains(.noEditableTextFocus),
                "\(command.title) shares its chord with a text field's own undo"
            )
        }
    }

    @Test("a focused text field greys the app's undo, and says why in the wording ⌘K shows")
    func aFocusedTextFieldExplainsItself() throws {
        let undo = try #require(registry.command(CommandID("cmd.undo")))

        let typing = CommandContext(hasEditableTextFocus: true, canUndo: true)
        #expect(undo.isEnabled(in: typing) == false)
        #expect(undo.unavailableReason(in: typing) == "Typing in a text field")

        // And the other direction, so this is a rule rather than a permanent disable.
        let page = CommandContext(hasEditableTextFocus: false, canUndo: true)
        #expect(undo.isEnabled(in: page))
        #expect(undo.unavailableReason(in: page) == nil)
    }
}
