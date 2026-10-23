// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CrabSpike",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/Rajaniraiyn/CefSwift.git", from: "0.1.0")
    ],
    targets: [
        .executableTarget(
            name: "CrabSpike",
            dependencies: [.product(name: "CefSwiftUI", package: "CefSwift")]
        )
    ]
)
