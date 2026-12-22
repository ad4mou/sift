// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sift",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Sift",
            path: "Sources/Sift",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "SiftTests",
            dependencies: ["Sift"],
            path: "Tests/SiftTests"
        ),
    ]
)
