// swift-tools-version:6.2
import PackageDescription

// MouseSpiderJS hosts JavaScript spiders on Apple's JavaScriptCore and implements the CatVod-style
// HTML helpers (`pdfh`, `pdfa`, `pd`) on top of a small, forgiving HTML parser. JavaScriptCore
// ships with iOS and macOS only, so this package is Apple-only.
let packageSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "MouseSpiderJS",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "MouseSpiderJS", targets: ["MouseSpiderJS"])
    ],
    targets: [
        .target(
            name: "MouseSpiderJS",
            swiftSettings: packageSettings
        ),
        .testTarget(
            name: "MouseSpiderJSTests",
            dependencies: ["MouseSpiderJS"],
            resources: [.copy("Fixtures")],
            swiftSettings: packageSettings
        ),
    ]
)
