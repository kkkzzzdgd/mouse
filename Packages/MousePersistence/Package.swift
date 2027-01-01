// swift-tools-version:6.2
import PackageDescription

// MousePersistence owns the on-device SQLite database: the GRDB queue, schema migrations and the
// stores for watch history, favorites, playback progress, search history and settings.
let packageSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "MousePersistence",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "MousePersistence", targets: ["MousePersistence"])
    ],
    dependencies: [
        .package(path: "../MouseCore"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
    ],
    targets: [
        .target(
            name: "MousePersistence",
            dependencies: [
                .product(name: "MouseModels", package: "MouseCore"),
                .product(name: "MouseSupport", package: "MouseCore"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            swiftSettings: packageSettings
        ),
        .testTarget(
            name: "MousePersistenceTests",
            dependencies: [
                "MousePersistence",
                .product(name: "MouseModels", package: "MouseCore"),
                .product(name: "MouseSupport", package: "MouseCore"),
            ],
            swiftSettings: packageSettings
        ),
    ]
)
