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
        // 5.2 has X-Wing (ML-KEM-768 + X25519) and rejects a short ciphertext.
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.2.0"),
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
