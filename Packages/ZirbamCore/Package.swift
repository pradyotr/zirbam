// swift-tools-version:5.9
// Pure-Swift core: storage, search, prompts, quote checking, provider HTTP calls.
// No UIKit/SwiftUI/PDFKit/Vision imports here: it must build and test on Linux too.
import PackageDescription

let package = Package(
    name: "ZirbamCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ZirbamCore", targets: ["ZirbamCore"]),
    ],
    targets: [
        .target(name: "ZirbamCore"),
        .testTarget(name: "ZirbamCoreTests", dependencies: ["ZirbamCore"]),
    ]
)
