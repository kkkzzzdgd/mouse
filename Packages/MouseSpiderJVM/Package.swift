// swift-tools-version:6.2
import PackageDescription

// MouseSpiderJVM runs JAR spiders on an embedded OpenJDK Mobile Zero VM.
// `OpenJDK.xcframework` and the `runtime/` tree are build artifacts produced by
// scripts/ci/build_openjdk_ios.sh and placed under Vendor/ by CI (not committed to git).
let package = Package(
    name: "MouseSpiderJVM",
    platforms: [.iOS(.v16), .macOS(.v14)],
    targets: [
        .target(
            name: "CMouseJVM",
            dependencies: ["OpenJDK"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include")
            ],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
                .unsafeFlags(["-Xlinker", "-all_load"]),
            ]
        ),
        .binaryTarget(
            name: "OpenJDK",
            path: "Vendor/OpenJDK.xcframework"
        ),
        .target(
            name: "MouseSpiderJVM",
            dependencies: ["CMouseJVM"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        .testTarget(
            name: "MouseSpiderJVMTests",
            dependencies: ["MouseSpiderJVM"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
    ]
)
