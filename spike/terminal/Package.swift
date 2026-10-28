// swift-tools-version: 6.0
//
// T0 of TERMINAL-PANEL.md: prove the *pinned* SwiftTerm (the newest release whose manifest is
// tools-version 6.0, loadable by this machine's Swift 6.0.3 / Xcode 16.2) builds and renders here —
// before the main package depends on it. Throwaway by construction, in its own package so it does not
// disturb the CEF spike's resolver.
//
// The pin is `.exact` on purpose: a `from:` range resolves to v1.99.x, whose manifest is
// swift-tools-version 6.2 and therefore *cannot be built* by this toolchain.
import PackageDescription

let package = Package(
    name: "TermSpike",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.20.0")
    ],
    targets: [
        .executableTarget(
            name: "TermSpike",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")]
        )
    ]
)
