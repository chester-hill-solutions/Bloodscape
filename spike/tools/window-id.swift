// Prints the window number of a process's on-screen, layer-0 window — the token `screencapture -l`
// wants. Small, because the point is to *see* the window, not to build a window framework.
//
// Why CoreGraphics and not System Events: `System Events` reported **zero** windows for a running
// CrabScape whose window the window server plainly had (measured 2026-10-24, a CEF app), while
// `CGWindowListCopyWindowInfo` reported it correctly. A capture tool that trusts the wrong oracle
// photographs an empty rectangle and calls it a finding.
//
//   swift window-id.swift <pid>      → the window number on stdout, or exit 3 if there is none
import CoreGraphics
import Foundation

let pid = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? -1
guard pid > 0 else {
    FileHandle.standardError.write(Data("usage: window-id <pid>\n".utf8))
    exit(2)
}

let list = CGWindowListCopyWindowInfo(
    [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
) as? [[String: Any]] ?? []

// Layer 0 is the normal window plane; CEF apps also own menus/tooltips on higher layers.
let mine = list.filter {
    ($0[kCGWindowOwnerPID as String] as? Int) == pid &&
        ($0[kCGWindowLayer as String] as? Int) == 0
}

guard let window = mine.first, let number = window[kCGWindowNumber as String] as? Int else {
    FileHandle.standardError.write(Data("no on-screen layer-0 window for pid \(pid)\n".utf8))
    exit(3)
}
print(number)
