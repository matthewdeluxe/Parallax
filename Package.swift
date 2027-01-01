// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Parallax",
    platforms: [.macOS(.v14)],
    dependencies: [
        // SFTP over SSH.
        // Patched copy of Citadel (see Vendor/Citadel/PATCHES.md).
        .package(path: "Vendor/Citadel"),
        // Patched copy of the swift-nio-ssh fork Citadel uses (see Vendor/swift-nio-ssh/PATCHES.md).
        .package(path: "Vendor/swift-nio-ssh"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.12.3"),
        // Embedded terminal for the terminal drawer.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", "1.11.0"..<"1.12.0"),
        // swift-collections 1.3+ needs the macOS 27 standard library; this toolchain builds against the 26 SDK.
        .package(url: "https://github.com/apple/swift-collections.git", "1.1.0"..<"1.3.0"),
        // Signed automatic updates.
        .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.11.2"),
    ],
    targets: [
        .executableTarget(
            name: "Parallax",
            dependencies: [
                .product(name: "Citadel", package: "Citadel"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/Parallax"
        ),
        // Unit tests (Swift Testing). Run with scripts/test.sh, which handles Command Line Tools-only setups.
        .testTarget(
            name: "ParallaxTests",
            dependencies: ["Parallax"],
            path: "Tests/ParallaxTests"
        ),
    ]
)
