// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "pebble-macos",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "PebbleProtocol", targets: ["PebbleProtocol"]),
        .library(name: "PebbleKit", targets: ["PebbleKit"]),
    ],
    targets: [
        .target(name: "PebbleProtocol"),
        .target(name: "PebbleKit"),
        .target(name: "PebbleControl", dependencies: ["PebbleProtocol"]),
        .executableTarget(name: "PebbleApp", dependencies: ["PebbleProtocol", "PebbleControl", "PebbleKit"]),
        .executableTarget(
            name: "pebble-try", dependencies: ["PebbleProtocol", "PebbleControl"], path: "Sources/PebbleTry"),
        .testTarget(name: "PebbleProtocolTests", dependencies: ["PebbleProtocol"]),
        .testTarget(name: "PebbleKitTests", dependencies: ["PebbleKit"]),
        .testTarget(name: "PebbleControlTests", dependencies: ["PebbleControl", "PebbleProtocol"]),
        .testTarget(name: "PebbleAppTests", dependencies: ["PebbleApp"]),
    ]
)
