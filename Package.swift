// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ResizeFinder",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "ResizeFinderCore",
            targets: ["ResizeFinderCore"]
        ),
        .executable(
            name: "resize-finder",
            targets: ["resize-finder"]
        ),
    ],
    targets: [
        .target(
            name: "ResizeFinderCore",
            path: "Sources/ResizeFinderCore"
        ),
        .executableTarget(
            name: "resize-finder",
            dependencies: ["ResizeFinderCore"],
            path: "Sources/resize-finder"
        ),
        .testTarget(
            name: "ResizeFinderCoreTests",
            dependencies: ["ResizeFinderCore"],
            path: "Tests/ResizeFinderCoreTests"
        ),
        .testTarget(
            name: "ResizeFinderAppTests",
            dependencies: ["resize-finder", "ResizeFinderCore"]
        ),
    ]
)
