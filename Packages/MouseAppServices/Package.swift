// swift-tools-version:6.2
import PackageDescription

// Service orchestration for the M2 browsing shell: subscriptions, CMS data loading,
// search performer bridging and history/favorites persistence. Pure Foundation,
// so it is testable on Linux/Windows as well as iOS.
let settings: [SwiftSetting] = [
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "MouseAppServices",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "MouseAppServices", targets: ["MouseAppServices"])
    ],
    dependencies: [
        .package(path: "../MouseCore"),
        .package(path: "../MouseNetworking"),
        .package(path: "../MousePersistence"),
    ],
    targets: [
        .target(
            name: "MouseAppServices",
            dependencies: [
                .product(name: "MouseModels", package: "MouseCore"),
                .product(name: "MouseConfig", package: "MouseCore"),
                .product(name: "MouseCms", package: "MouseCore"),
                .product(name: "MouseSearch", package: "MouseCore"),
                .product(name: "MouseSupport", package: "MouseCore"),
                .product(name: "MouseNetworking", package: "MouseNetworking"),
                .product(name: "MousePersistence", package: "MousePersistence"),
            ],
            swiftSettings: settings
        ),
        .testTarget(
            name: "MouseAppServicesTests",
            dependencies: ["MouseAppServices"],
            swiftSettings: settings
        ),
    ]
)
