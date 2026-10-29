// swift-tools-version: 6.0
import PackageDescription

// The dependency graph *is* the architecture here (ARCHITECTURE.md §1):
//
//   EngineBridge   ← the seam. No CEF, no product logic.
//   BaseKit        ← domain models, utilities
//   UI             ← design system + AppKit bridges
//   Features       ← product surfaces (AppShell, Sidebar, CommandBar, …)
//   AgentSurface   ← MCP + policy. Only the two executables depend on it, never a library, so it
//                    stays removable (AGENT-SURFACE.md §9).
//   CefEngine      ← the ONLY module that may import CefSwift
//   CrabApp        ← composition root; the ONE place that picks a backend
//
// `scripts/check-engine-seam.sh` enforces the "only CefEngine/CrabApp may import CEF" rule,
// because a convention that isn't checked is a convention that erodes.
let package = Package(
    name: "crab-browser",
    platforms: [.macOS(.v14)],
    products: [
        // Named explicitly rather than left to SwiftPM's implicit product generation, because the
        // *binary* name is part of the agent contract: `AGENT-SURFACE.md` §7 says the agent spawns
        // `crab-mcp`, and `scripts/*` and the docs name `CrabApp`.
        .executable(name: "CrabApp", targets: ["CrabApp"]),
        .executable(name: "crab-mcp", targets: ["CrabMCP"]),
        // The developer front (AGENT-SURFACE.md §7's tier-1 socket, with a command line over it).
        // It ships no model and makes no decisions; it is a client of the same MCP surface an agent
        // uses, which is what keeps "agent-first, no bundled AI" true in the tooling as well.
        .executable(name: "crab", targets: ["CrabCLI"]),
    ],
    dependencies: [
        .package(path: "Vendor/CefSwift"),
        // The terminal component (TERMINAL-PANEL.md §2). Pinned **exactly** to the newest release
        // whose manifest is `swift-tools-version:6.0`: a `from:` range resolves to v1.99.x, whose
        // manifest is tools-version 6.2 and *cannot be built* by this machine's Swift 6.0.3. T0
        // proved the pinned build here, clean. Kept to one module (`TerminalKit`) exactly as CEF is
        // kept to `CefEngine`, so swapping the terminal component is a change in one place.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.20.0")
    ],
    targets: [
        .target(name: "EngineBridge"),

        // A tiny C shim for the macOS TCP table. The CDP attachment detector must count established
        // sockets without a subprocess, and the kernel's `xtcpcb64` layout is not reliably imported
        // into Swift; C is the honest place to read it.
        .target(name: "TCPProbe", path: "Sources/TCPProbe"),

        .target(name: "BaseKit", dependencies: ["EngineBridge", "TCPProbe"]),

        .target(name: "UI", dependencies: ["EngineBridge", "BaseKit"]),

        // The terminal dock's provider (TERMINAL-PANEL.md). Like `CefEngine`, this is the ONE module
        // that may import its risky dependency (SwiftTerm); `scripts/check-engine-seam.sh` fails the
        // build if anything else imports it. It exposes SwiftUI/AppKit types only — never a SwiftTerm
        // type — so the seam survives.
        .target(
            name: "TerminalKit",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")]
        ),

        .target(name: "Features", dependencies: ["EngineBridge", "BaseKit", "UI", "TerminalKit"]),

        // Nothing depends on AgentSurface: it is removable, and that is the point
        // (AGENT-SURFACE.md §9).
        .target(name: "AgentSurface", dependencies: ["EngineBridge", "BaseKit"]),

        .target(
            name: "CefEngine",
            dependencies: [
                "EngineBridge",
                .product(name: "CefKit", package: "CefSwift"),
                .product(name: "CefSwiftUI", package: "CefSwift"),
            ]
        ),

        .executableTarget(
            name: "CrabApp",
            dependencies: ["CefEngine", "Features", "UI", "BaseKit", "EngineBridge", "AgentSurface"]
        ),

        // The tier-1 stdio front (AGENT-SURFACE.md §7). Deliberately thin: it owns no state and no
        // protocol, so the MCP implementation exists exactly once, in AgentSurface.
        .executableTarget(
            name: "CrabMCP",
            dependencies: ["AgentSurface", "BaseKit", "EngineBridge"]
        ),

        // The CLI's pure parts — argument parsing, the mcp.json fragment, and ToolResult
        // formatting — split out so they are testable without a running browser or a socket.
        .target(name: "CrabCLIKit"),

        // The developer front. A client of the same socket and protocol `crab-mcp` uses, so the
        // command line cannot drift from the agent surface.
        .executableTarget(
            name: "CrabCLI",
            dependencies: ["CrabCLIKit", "AgentSurface", "BaseKit", "EngineBridge"]
        ),

        // The CEF layer's own test target. It depends on `CefEngine` — and so on CefKit — but the tests
        // here exercise only the **pure** event construction, which is AppKit and seam values, so no CEF
        // code runs and no runtime is loaded. The *delivery* into CEF's renderer cannot be asserted from a
        // process without a real browser; that half is verified live.
        .testTarget(
            name: "CefEngineTests",
            dependencies: ["CefEngine", "EngineBridge"]
        ),

        .testTarget(
            name: "BaseKitTests",
            dependencies: ["BaseKit", "EngineBridge"]
        ),

        // A separate test target because `AgentSurface` is a leaf by design (AGENT-SURFACE.md §9):
        // it must be testable without dragging in the app, the controller or CEF.
        .testTarget(
            name: "AgentSurfaceTests",
            dependencies: ["AgentSurface", "BaseKit", "EngineBridge"]
        ),

        // `Features` had no test target and there was no engine double anywhere in the repo, so
        // the controller's mutating path could only be verified by hand. The fake engine this
        // target carries is what makes that path drivable (W2).
        .testTarget(
            name: "FeaturesTests",
            dependencies: ["Features", "BaseKit", "EngineBridge", "UI"]
        ),

        // The CLI's pure layer: parsing, the mcp.json fragment, and ToolResult formatting.
        .testTarget(
            name: "CrabCLIKitTests",
            dependencies: ["CrabCLIKit"]
        ),
    ]
)
