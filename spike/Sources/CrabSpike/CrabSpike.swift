import SwiftUI
import CefSwiftUI

/// crab-browser engine spike.
///
/// Purpose: prove the assumptions in `ARCHITECTURE.md` §1 before any product code exists.
///
///   1. CEF boots inside a properly assembled, signed `.app` with the five helper bundles.
///   2. A windowed `CefWebView` renders into a native `NSView` with working input.
///   3. **Two** of them compose side by side — the split-view case that decides whether the
///      windowed-first choice holds, or whether we need off-screen rendering after all.
///   4. The CDP endpoint comes up on loopback, which is the page-level half of the agent
///      surface (`AGENT-SURFACE.md` §1) and the Playwright/Puppeteer compatibility story.
@main
struct CrabSpike: CefSwiftApp {

    /// CEF runtime configuration.
    ///
    /// The remote-debugging port is the whole point of this spike's item 4: if CDP is
    /// reachable here, the agent surface has a foundation and we do not have to build
    /// page-level automation ourselves.
    ///
    /// Hard-coded to loopback. Per `AGENT-SURFACE.md` §7 ("The second port nobody
    /// remembers"), CDP is unauthenticated by design and must never face a network —
    /// if remote CDP is ever needed, it gets tunnelled, not bound.
    @MainActor static var cefConfiguration: CefConfiguration {
        var config = CefConfiguration.default
        config.remoteDebuggingPort = 9222
        return config
    }

    var body: some Scene {
        WindowGroup("crab spike") {
            SplitSpike()
        }
    }
}

/// Two browsers in one window — deliberately the closest thing to Arc's split view.
struct SplitSpike: View {
    private let leftURL = URL(string: "https://example.com")!
    private let rightURL = URL(string: "https://developer.mozilla.org")!

    var body: some View {
        VStack(spacing: 0) {
            // The actual test: does a windowed CEF browser compose in a native layout
            // next to another independent CEF browser?
            HStack(spacing: 0) {
                CefWebView(url: leftURL)
                Divider()
                CefWebView(url: rightURL)
            }

            Divider()

            HStack(spacing: 12) {
                Circle()
                    .fill(.green)
                    .frame(width: 8, height: 8)
                Text("CEF running · two windowed Alloy browsers, independent processes")
                Spacer()
                // Note: CEF binds IPv6 loopback only. `127.0.0.1:9222` is NOT this app —
                // on a machine running Chrome it attaches to Chrome instead. See
                // ARCHITECTURE.md "Spike results".
                Text("CDP: http://[::1]:9222/json")
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .frame(minWidth: 1000, minHeight: 640)
    }
}
