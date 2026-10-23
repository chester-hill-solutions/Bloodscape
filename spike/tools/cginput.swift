// Synthesised input: a keystroke with modifiers, or a right-click. Small, because the point is to *see* the
// result, not to build an input framework.
//
//   swift cginput.swift key <virtualKey> <mode>     mode: 0 none · 1 ⌘ · 2 ⌥ · 3 ⌘⌥
//   swift cginput.swift rclick <x> <y>
//
// Virtual keys used here: ↓ = 125, ↑ = 126 (the two the pane-focus commands claim).
import ApplicationServices
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: key <vk> <mode> | rclick <x> <y>"); exit(2) }
guard AXIsProcessTrusted() else {
    print("NOT TRUSTED — events dropped silently; a null result is inconclusive"); exit(3)
}
let source = CGEventSource(stateID: .hidSystemState)

switch args[1] {
case "key":
    let vk = CGKeyCode(UInt16(args[2]) ?? 0)
    let mode = Int(args[3]) ?? 0
    var flags: CGEventFlags = []
    if mode & 1 != 0 { flags.insert(.maskCommand) }
    if mode & 2 != 0 { flags.insert(.maskAlternate) }
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: source, virtualKey: vk, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
        usleep(80_000)
    }
    print("posted key vk=\(vk) mode=\(mode)")

case "rclick":
    guard let x = Double(args[2]), let y = Double(args[3]) else { exit(2) }
    let p = CGPoint(x: x, y: y)
    for type in [CGEventType.rightMouseDown, .rightMouseUp] {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .right)?
            .post(tap: .cghidEventTap)
        usleep(90_000)
    }
    print("posted right-click at (\(x), \(y))")

default:
    print("unknown command \(args[1])"); exit(2)
}
