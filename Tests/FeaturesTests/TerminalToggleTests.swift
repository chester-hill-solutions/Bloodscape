import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Show/Hide Terminal — the dock's own visibility, mirroring the toolbar's.
///
/// The dock is **person-only and session-scoped** (`TERMINAL-PANEL.md` T1): no agent tool sets it,
/// and it does not persist. The whole surface a test can reach without a live PTY is the flag and
/// the catalogue row, which is what these cover.
@MainActor
@Suite("Show/Hide terminal")
struct TerminalToggleTests {

    private func makeController() -> BrowserController {
        BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
    }

    @Test("the terminal starts hidden")
    func terminalStartsHidden() {
        #expect(makeController().isTerminalPresented == false)
    }

    @Test("the toggle shows the dock and hides it again")
    func togglingTheTerminal() {
        let controller = makeController()

        controller.perform(CommandID("cmd.toggleTerminal"))
        #expect(controller.isTerminalPresented)

        controller.perform(CommandID("cmd.toggleTerminal"))
        #expect(controller.isTerminalPresented == false)
    }

    /// The command is advertised **with a key**, so it must be implemented — the dead-shortcut guard
    /// (`CommandRegistryTests.testShortcutBearingUnimplementedCommandsAreKnownByName`) is the other
    /// half of this, and it fails first if `cmd.toggleTerminal` ever lands in `unimplemented`.
    @Test("the command is advertised with ⌃` and is not declared unimplemented")
    func theCommandIsAdvertisedAndImplemented() {
        let id = CommandID("cmd.toggleTerminal")
        let command = CommandCatalog.all.first { $0.id == id }

        #expect(command?.shortcut == KeyChord("`", .control))
        #expect(CommandCatalog.isUnimplemented(id) == false)
    }
}
