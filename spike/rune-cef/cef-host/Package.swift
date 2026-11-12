// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CrabRuneCEF",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CrabRuneCEF", type: .dynamic, targets: ["CrabRuneCEF"]),
        .executable(name: "rune-cef-helper", targets: ["RuneCEFHelper"])
    ],
    dependencies: [.package(path: "../../../Vendor/CefSwift")],
    targets: [
        .target(name: "NativeAXBridge", publicHeadersPath: "include", linkerSettings: [.linkedFramework("AppKit")]),
        .target(name: "CrabRuneCEF", dependencies: [.product(name: "CefKit", package: "CefSwift"), "NativeAXBridge"]),
        .executableTarget(name: "RuneCEFHelper", dependencies: [.product(name: "CefKit", package: "CefSwift")]),
        .testTarget(name: "CrabRuneCEFTests", dependencies: [
            "CrabRuneCEF", .product(name: "CefKit", package: "CefSwift")
        ])
    ]
)
