// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Parallax",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Parallax",
            path: "Sources/Parallax"
        )
    ]
)
