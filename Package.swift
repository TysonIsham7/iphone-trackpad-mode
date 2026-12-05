// swift-tools-version: 5.9
// The apps themselves are the Xcode targets. This package builds the shared
// core and its tests on any platform, including Linux.
import PackageDescription

let package = Package(
    name: "iPhoneTrackpadMode",
    products: [
        .library(name: "TrackpadCore", targets: ["TrackpadCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.8.0"),
    ],
    targets: [
        .target(
            name: "TrackpadCore",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            path: "Shared"
        ),
        .testTarget(
            name: "TrackpadCoreTests",
            dependencies: ["TrackpadCore"],
            path: "Tests"
        ),
    ]
)
