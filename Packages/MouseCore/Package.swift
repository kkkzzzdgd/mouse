// swift-tools-version:6.2
import PackageDescription

// MouseCore is the platform-agnostic heart of the app. Every target here must build and pass
// tests on Windows, Linux, macOS and iOS, so no target imports Apple frameworks beyond Foundation
// (enforced by the `core_is_platform_agnostic` rule in `.swiftlint.yml`).
//
// All targets use the Swift 6 language mode (the default for tools-version 6.x), which makes
// data-race safety a compile-time guarantee, and escalate every warning to an error.
let coreSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "MouseCore",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "MouseModels", targets: ["MouseModels"]),
        .library(name: "MouseConfig", targets: ["MouseConfig"]),
        .library(name: "MouseCms", targets: ["MouseCms"]),
        .library(name: "MouseSupport", targets: ["MouseSupport"]),
        .library(name: "MouseSearch", targets: ["MouseSearch"]),
        .library(name: "MouseM3U8", targets: ["MouseM3U8"]),
        .library(name: "MousePlaybackLogic", targets: ["MousePlaybackLogic"]),
        .library(name: "MouseSubtitles", targets: ["MouseSubtitles"]),
        .library(name: "MouseDanmaku", targets: ["MouseDanmaku"]),
    ],
    targets: [
        .target(name: "MouseModels", swiftSettings: coreSettings),
        .testTarget(name: "MouseModelsTests", dependencies: ["MouseModels"], swiftSettings: coreSettings),
        .target(name: "MouseConfig", dependencies: ["MouseModels"], swiftSettings: coreSettings),
        .testTarget(name: "MouseConfigTests", dependencies: ["MouseConfig"], swiftSettings: coreSettings),
        .target(name: "MouseCms", dependencies: ["MouseModels"], swiftSettings: coreSettings),
        .testTarget(name: "MouseCmsTests", dependencies: ["MouseCms", "MouseConfig"], swiftSettings: coreSettings),
        .target(name: "MouseSupport", dependencies: ["MouseModels"], swiftSettings: coreSettings),
        .testTarget(name: "MouseSupportTests", dependencies: ["MouseSupport"], swiftSettings: coreSettings),
        .target(name: "MouseSearch", dependencies: ["MouseModels"], swiftSettings: coreSettings),
        .testTarget(name: "MouseSearchTests", dependencies: ["MouseSearch"], swiftSettings: coreSettings),
        .target(name: "MouseM3U8", dependencies: ["MouseModels"], swiftSettings: coreSettings),
        .testTarget(name: "MouseM3U8Tests", dependencies: ["MouseM3U8"], swiftSettings: coreSettings),
        .target(name: "MousePlaybackLogic", dependencies: ["MouseModels"], swiftSettings: coreSettings),
        .testTarget(
            name: "MousePlaybackLogicTests", dependencies: ["MousePlaybackLogic"],
            swiftSettings: coreSettings),
        .target(name: "MouseSubtitles", dependencies: ["MouseModels"], swiftSettings: coreSettings),
        .testTarget(name: "MouseSubtitlesTests", dependencies: ["MouseSubtitles"], swiftSettings: coreSettings),
        .target(name: "MouseDanmaku", dependencies: ["MouseModels"], swiftSettings: coreSettings),
        .testTarget(name: "MouseDanmakuTests", dependencies: ["MouseDanmaku"], swiftSettings: coreSettings),
    ]
)
