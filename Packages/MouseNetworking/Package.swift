// swift-tools-version:6.2
import PackageDescription

// MouseNetworking hosts everything that talks to the network through Foundation: the URLSession
// transport behind MouseCms, and later the cookie store, proxy and DoH paths. It builds on
// macOS, Linux and Windows because corelibs-foundation provides URLSession everywhere.
let packageSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "MouseNetworking",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "MouseNetworking", targets: ["MouseNetworking"])
    ],
    dependencies: [
        .package(path: "../MouseCore")
    ],
    targets: [
        .target(
            name: "MouseNetworking",
            dependencies: [
                .product(name: "MouseCms", package: "MouseCore"),
                .product(name: "MouseModels", package: "MouseCore"),
            ],
            swiftSettings: packageSettings
        ),
        .testTarget(
            name: "MouseNetworkingTests",
            dependencies: [
                "MouseNetworking",
                .product(name: "MouseCms", package: "MouseCore"),
                .product(name: "MouseModels", package: "MouseCore"),
            ],
            swiftSettings: packageSettings
        ),
    ]
)
