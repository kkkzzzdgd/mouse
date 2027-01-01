// swift-tools-version:6.2
import PackageDescription

// MousePlayer defines the PlaybackEngine contract shared by our two player kernels:
// AVPlayer (HLS, HDR/Dolby Vision, AirPlay, PiP) and libmpv via MPVKit (unusual containers,
// RTSP/RTMP, libass subtitles, GLSL), plus the loopback proxy that injects request headers into
// playlists and segments on behalf of AVPlayer.
let packageSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "MousePlayer",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "MousePlayer", targets: ["MousePlayer"])
    ],
    dependencies: [
        .package(path: "../MouseCore"),
        .package(url: "https://github.com/MPVKit/MPVKit.git", exact: "1.1.1"),
    ],
    targets: [
        .target(
            name: "MousePlayer",
            dependencies: [
                .product(name: "MouseModels", package: "MouseCore"),
                .product(name: "MPVKit", package: "MPVKit"),
            ],
            swiftSettings: packageSettings,
            linkerSettings: [
                .linkedFramework("CoreText"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("UIKit"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Accelerate"),
            ]
        ),
        .testTarget(
            name: "MousePlayerTests",
            dependencies: ["MousePlayer"],
            swiftSettings: packageSettings
        ),
    ]
)
