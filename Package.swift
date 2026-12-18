// swift-tools-version: 6.0
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let supportPath = FileManager.default.fileExists(atPath: "\(root)/../Shared/MacSupport/Package.swift")
    ? "../Shared/MacSupport" : "Vendor/MacSupport"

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
    dependencies: [.package(path: supportPath)],
    targets: [
        .target(
            name: "ResizeFinderCore",
            path: "Sources/ResizeFinderCore"
        ),
        .executableTarget(
            name: "resize-finder",
            dependencies: [
                "ResizeFinderCore",
                .product(name: "LoginItems", package: "MacSupport"),
                .product(name: "SettingsUI", package: "MacSupport"),
                .product(name: "WindowAccess", package: "MacSupport"),
            ],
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
