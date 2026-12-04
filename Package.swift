// swift-tools-version: 5.9
// The apps themselves are the Xcode targets. This package builds the shared
// core and its tests on any platform, including Linux.
import PackageDescription

let package = Package(
    name: "iPhoneTrackpadMode",
    products: [
        .library(name: "TrackpadCore", targets: ["TrackpadCore"]),
    ],
    targets: [
        .target(name: "TrackpadCore", path: "Shared"),
        .testTarget(
            name: "TrackpadCoreTests",
            dependencies: ["TrackpadCore"],
            path: "Tests"
        ),
    ]
)
