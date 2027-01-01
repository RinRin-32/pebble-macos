// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "pebble-macos",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "PebbleProtocol", targets: ["PebbleProtocol"]),
        .library(name: "PebbleKit", targets: ["PebbleKit"]),
    ],
    dependencies: [
        // Apple's, Apache 2.0. Pinned: a new version is a change to look at.
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0"),
        // Comes with it anyway. Named here to look how deep a text is nested.
        .package(url: "https://github.com/swiftlang/swift-cmark.git", exact: "0.9.0"),
    ],
    targets: [
        .target(name: "PebbleProtocol"),
        .target(
            name: "PebbleKit",
            dependencies: [
                "PebbleProtocol", .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
            ]),
        .target(name: "PebbleControl", dependencies: ["PebbleProtocol"]),
        .executableTarget(name: "PebbleApp", dependencies: ["PebbleProtocol", "PebbleControl", "PebbleKit"]),
        .executableTarget(
            name: "pebble-try", dependencies: ["PebbleProtocol", "PebbleControl"], path: "Sources/PebbleTry"),
        .testTarget(name: "PebbleProtocolTests", dependencies: ["PebbleProtocol"]),
        .testTarget(name: "PebbleKitTests", dependencies: ["PebbleKit"], resources: [.copy("Recordings")]),
        .testTarget(name: "PebbleControlTests", dependencies: ["PebbleControl", "PebbleProtocol"]),
        .testTarget(name: "PebbleAppTests", dependencies: ["PebbleApp"]),
    ]
)
