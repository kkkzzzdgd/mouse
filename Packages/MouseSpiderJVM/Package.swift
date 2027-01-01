// swift-tools-version:6.2
import PackageDescription

// MouseSpiderJVM runs JAR spiders on an embedded OpenJDK Mobile Zero VM.
// JNI headers are staged into Sources/CMouseJVM/include by CI, and the JVM static
// sub-archives are linked by CI's linker flags (`-force_load` on each original `.a`)
// so no same-named object members are lost and no command-line launcher (libjli) conflicts arise.
let package = Package(
    name: "MouseSpiderJVM",
    platforms: [.iOS(.v16), .macOS(.v14)],
    targets: [
        .target(
            name: "CMouseJVM",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
            ]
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
