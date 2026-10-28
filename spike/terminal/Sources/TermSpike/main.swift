// T0 spike (TERMINAL-PANEL.md): does the *pinned* SwiftTerm build and render on this toolchain,
// and what environment does a spawned shell actually see?
//
// It answers three things and writes two of them to files, so the result is machine-readable rather
// than a screenshot someone has to squint at:
//   1. the app's own environment (what a Finder launch gives it),
//   2. the login shell's PATH, measured by asking it (the app inherits a minimal env, so this is the
//      real "does Homebrew survive?" test),
//   3. a live render of a PTY-backed terminal.
//
// Throwaway. Not imported by anything.

import AppKit
import Foundation
import SwiftTerm

// MARK: - Measurements first (they run before the window, and survive a headless run)

let outDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("out")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func write(_ name: String, _ text: String) {
    try? text.write(to: outDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
}

let appEnv = ProcessInfo.processInfo.environment
let appPATH = appEnv["PATH"] ?? "<none>"
let appSHELL = appEnv["SHELL"] ?? "<none>"
print("app PATH=\(appPATH)")
print("app SHELL=\(appSHELL)")
write("app-environment.txt", "app PATH=\(appPATH)\napp SHELL=\(appSHELL)\n")

/// What a **login** shell makes of the app's (minimal) environment. This is the measurement that
/// decides whether the panel needs `zsh -l`.
func capture(_ executable: String, _ arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? "<unreadable>"
    } catch {
        return "failed: \(error)\n"
    }
}

let loginEnv = capture("/bin/zsh", ["-lc", "echo PATH=$PATH; echo SHELL=$SHELL"])
print("--- login shell (zsh -l) from the app's environment ---\n\(loginEnv)")
write("login-shell-environment.txt", loginEnv)

let interactiveEnv = capture("/bin/zsh", ["-c", "echo PATH=$PATH"])
write("interactive-shell-environment.txt", interactiveEnv)

// MARK: - The live PTY, rendered

let app = NSApplication.shared
app.setActivationPolicy(.regular)

let frame = NSRect(x: 0, y: 0, width: 900, height: 520)
let window = NSWindow(
    contentRect: frame,
    styleMask: [.titled, .closable, .resizable],
    backing: .buffered,
    defer: false
)
window.title = "TermSpike — SwiftTerm 1.20.0"

let terminal = LocalProcessTerminalView(frame: frame)
terminal.autoresizingMask = [.width, .height]
window.contentView = terminal
window.center()
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

// A **login** interactive zsh. The `-l` is not cosmetic: SwiftTerm's default environment
// (`Terminal.getEnvironmentVariables`) omits PATH entirely, so a non-login shell would come up
// without Homebrew on PATH. The `-c` prints the evidence into the terminal, then `exec` leaves a
// live interactive login shell for the screenshot.
terminal.startProcess(
    executable: "/bin/zsh",
    args: [
        "-l", "-c",
        "printf '\\033[1mTermSpike: SwiftTerm 1.20.0 renders, PTY is live\\033[0m\\n'; "
            + "echo \"SHELL=$SHELL\"; echo \"PATH=$PATH\"; "
            + "echo; exec /bin/zsh -il"
    ]
)

app.run()
