// swift-tools-version:6.2
import PackageDescription

// MouseSniffer turns a web page URL into a playable media address. On iOS 16 it hooks requests
// from inside the page (fetch, XMLHttpRequest and media elements) via WKUserScript; later milestones
// add WKWebExtensionController on iOS 18.4+ and visible verification pages.
let packageSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "MouseSniffer",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "MouseSniffer", targets: ["MouseSniffer"])
    ],
    targets: [
        .target(
            name: "MouseSniffer",
            swiftSettings: packageSettings
        ),
        .testTarget(
            name: "MouseSnifferTests",
            dependencies: ["MouseSniffer"],
            resources: [.copy("Fixtures")],
            swiftSettings: packageSettings
        ),
    ]
)
