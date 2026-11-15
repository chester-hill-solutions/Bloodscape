import AppKit
import BaseKit
import Foundation

/// Bridge from Cocoa AppleScript commands to the window registry.
///
/// AppleScript runs as the person, not as an agent, so the acting path reuses the person's own code path (`openTab`).
@MainActor
private enum AppleScriptBridgeInternal {
    static weak var registry: WindowRegistry?

    static func openURL(_ url: URL) {
        registry?.keyController?.openTab(url: url, in: .unpinned)
    }
}

@objc(CrabOpenURLCommand)
public final class CrabOpenURLCommand: NSScriptCommand {
    override public func performDefaultImplementation() -> Any? {
        guard let parameter = directParameter as? String ?? (directParameter as? NSString).map({ $0 as String }),
              let url = Self.parseURL(parameter) else {
            return nil
        }
        DispatchQueue.main.async {
            AppleScriptBridgeInternal.openURL(url)
        }
        return nil
    }

    /// Conservative parse: prefer explicit `https`/`http` schemes; otherwise coerce to `https://`.
    /// Returns `nil` rather than guessing on degenerate strings.
    static func parseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }

        if trimmed.lowercased().hasPrefix("https://") || trimmed.lowercased().hasPrefix("http://") {
            return URL(string: trimmed)
        }
        if trimmed.contains("://") {
            return nil
        }
        return URL(string: "https://\(trimmed)")
    }
}

/// Call from `CrabMain` to keep the command classes available to the runtime and
/// to wire the registry in. Keeps symbols referenced; SwiftPM's static archive
/// would otherwise drop `CrabOpenURLCommand` unreferenced.
@objc(AppleScriptBridge)
public final class AppleScriptBridge: NSObject {
    @MainActor public static func installScriptingBridge(registry: WindowRegistry) {
        AppleScriptBridgeInternal.registry = registry
        // Touch both symbols so dead-code stripping cannot cull them.
        _ = CrabOpenURLCommand.self
    }
}
