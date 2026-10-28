import AppKit
import SwiftTerm
import SwiftUI

/// A live local shell, hosted in SwiftUI. The **only** type in the product that touches SwiftTerm.
///
/// The seam is deliberate and mirrors `CefEngine`: `scripts/check-engine-seam.sh` fails the build if
/// any module but `TerminalKit` imports `SwiftTerm`, so replacing the terminal component later is a
/// change in one place rather than a sweep of the product. Nothing SwiftTerm-shaped crosses this
/// boundary — `NSViewType` is plain `NSView`, and the terminal is held privately by the coordinator.
///
/// ## Two things T0 measured, both encoded here (`TERMINAL-PANEL.md` §3)
///
/// 1. **A login shell, not a plain one.** SwiftTerm's default child environment deliberately omits
///    `PATH` (`Terminal.getEnvironmentVariables`), so a non-login shell comes up with no Homebrew —
///    `brew`, `node`, `gh` all "not found". `zsh -l` sources `/etc/zprofile`, which restores the
///    daily-driver `PATH`. This is not a preference; it is the difference between a usable shell and
///    a reported bug.
/// 2. **A home directory, not `/`.** A Finder-launched app's working directory is `/`. The shell is
///    started in `$HOME` so the first prompt lands somewhere a person recognises.
public struct TerminalPanelView: NSViewRepresentable {
    /// Plain `NSView` on purpose: exposing `LocalProcessTerminalView` here would put a SwiftTerm type
    /// in the product's public surface and defeat the seam.
    public typealias NSViewType = NSView

    public init() {}

    public func makeNSView(context: Context) -> NSView {
        let container = TerminalContainer(frame: .zero)
        container.autoresizesSubviews = true

        let terminal = LocalProcessTerminalView(frame: .zero)
        terminal.autoresizingMask = [.width, .height]
        // Marks the view as the terminal so the app's shortcut layer can tell "the shell has the
        // keyboard" without importing SwiftTerm (`TerminalFocus`). The contract is an identifier, not
        // a type, precisely so `ShortcutDispatcher` never learns about SwiftTerm.
        terminal.identifier = NSUserInterfaceItemIdentifier(TerminalFocus.marker)
        container.addSubview(terminal)
        container.terminal = terminal
        context.coordinator.adopt(terminal)

        terminal.startProcess(
            executable: "/bin/zsh",
            args: ["-l"],
            environment: nil,
            execName: nil,
            currentDirectory: NSHomeDirectory()
        )
        return container
    }

    public func updateNSView(_ nsView: NSView, context: Context) {}

    /// Ends the shell when the dock goes away, so toggling the terminal does not leak a `zsh` per
    /// toggle. App quit is handled by the coordinator's termination observer below; window close is
    /// measured by `spike/tools/terminal-lifetime.sh` (`TERMINAL-PANEL.md` T3).
    public static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.shutdown()
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    /// Holds the terminal for the lifetime of the hosted view, and ends it when the app quits.
    ///
    /// Quitting is the one exit path SwiftUI does not promise to dismantle views for, so it is handled
    /// here explicitly instead of depending on teardown order. `kill -9` and a crash cannot run code at
    /// all — those are the PTY's job (the shell is the session leader on that terminal, so the kernel
    /// hangs it up), and `spike/tools/terminal-lifetime.sh` measures that rather than trusting it.
    ///
    /// `shutdown()` is idempotent because two paths call it — the view's teardown and app termination —
    /// and whichever runs first must win.
    @MainActor
    public final class Coordinator: NSObject {
        private var terminal: LocalProcessTerminalView?
        private var isShutDown = false

        public override init() {
            super.init()
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(applicationWillTerminate),
                name: NSApplication.willTerminateNotification,
                object: nil
            )
        }

        func adopt(_ terminal: LocalProcessTerminalView) {
            self.terminal = terminal
        }

        /// Ends the shell once: `terminate()` closes the master fd (hanging up the foreground job) and
        /// sends `SIGTERM` to the shell.
        func shutdown() {
            guard !isShutDown else { return }
            isShutDown = true
            terminal?.terminate()
            terminal?.removeFromSuperview()
            terminal = nil
        }

        @objc private func applicationWillTerminate() {
            shutdown()
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}

/// The identifier that marks the terminal view (`TERMINAL-PANEL.md` T2).
///
/// `ShortcutDispatcher` has to answer "does the shell hold the keyboard?" to decide the key set, and it
/// must answer it *without* importing SwiftTerm — that is the seam this module exists to hold. So the
/// question is asked of an **identifier**, not a type: `TerminalPanelView` stamps it on the terminal,
/// and the app's `CommandContext.hasTerminalFocus` reads it back.
public enum TerminalFocus {
    public static let marker = "crab.terminal"
}

/// Focuses the shell the moment the dock appears, so a person can type at once — VS Code's behaviour,
/// and what makes the T1 gate's "the panel holds focus for typing" true on open rather than after a
/// click. Done on `viewDidMoveToWindow` rather than in `makeNSView` because a view cannot become first
/// responder until it is in a window; SwiftUI attaches it a turn later.
private final class TerminalContainer: NSView {
    weak var terminal: NSView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let terminal, window != nil else { return }
        _ = window?.makeFirstResponder(terminal)
    }
}
