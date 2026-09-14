// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "VoxeliaCore",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .tvOS(.v18),
        .visionOS(.v2),
    ],
    products: [
        .library(name: "VoxeliaSpatial", targets: ["VoxeliaSpatial"]),
        .library(name: "VoxeliaCore", targets: ["VoxeliaCore"]),
        .library(name: "VoxeliaStorage", targets: ["VoxeliaStorage"]),
        .library(name: "VoxeliaExecution", targets: ["VoxeliaExecution"]),
        .library(name: "VoxeliaImaging", targets: ["VoxeliaImaging"]),
        .library(name: "VoxeliaCompression", targets: ["VoxeliaCompression"]),
        .library(name: "VoxeliaGeometry", targets: ["VoxeliaGeometry"]),
        .library(name: "VoxeliaRendering", targets: ["VoxeliaRendering"]),
        .library(name: "VoxeliaInteraction", targets: ["VoxeliaInteraction"]),
        .library(name: "VoxeliaCPU", targets: ["VoxeliaCPU"]),
        .library(name: "VoxeliaMetal", targets: ["VoxeliaMetal"]),
        .library(
            name: "VoxeliaPhotorealistic",
            targets: ["VoxeliaPhotorealistic"]
        ),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "VoxeliaSpatial",
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaCore",
            dependencies: ["VoxeliaSpatial"],
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaStorage",
            dependencies: ["VoxeliaCore"],
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaExecution",
            dependencies: ["VoxeliaStorage", "VoxeliaCore"],
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaImaging",
            dependencies: [
                "VoxeliaExecution",
                "VoxeliaStorage",
                "VoxeliaCore",
                "VoxeliaSpatial",
            ],
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaCompression",
            dependencies: ["VoxeliaCore"],
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaGeometry",
            dependencies: ["VoxeliaCore", "VoxeliaSpatial"],
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaRendering",
            dependencies: [
                "VoxeliaImaging",
                "VoxeliaGeometry",
                "VoxeliaStorage",
                "VoxeliaCore",
                "VoxeliaSpatial",
                "VoxeliaExecution",
            ],
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaInteraction",
            dependencies: ["VoxeliaCore", "VoxeliaRendering", "VoxeliaImaging"],
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaCPU",
            dependencies: [
                "VoxeliaImaging",
                "VoxeliaRendering",
                "VoxeliaStorage",
                "VoxeliaGeometry",
                "VoxeliaExecution",
                "VoxeliaCore",
                "VoxeliaSpatial",
            ],
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaMetal",
            dependencies: [
                "VoxeliaCore",
                "VoxeliaStorage",
                "VoxeliaExecution",
                "VoxeliaImaging",
                "VoxeliaRendering",
                "VoxeliaSpatial",
            ],
            resources: [.copy("Resources/Metal")],
            swiftSettings: [.strictMemorySafety()]
        ),
        .target(
            name: "VoxeliaPhotorealistic",
            dependencies: ["VoxeliaCore", "VoxeliaRendering"],
            swiftSettings: [.strictMemorySafety()]
        ),
        .testTarget(
            name: "VoxeliaCoreFoundationTests",
            dependencies: [
                "VoxeliaSpatial",
                "VoxeliaCore",
                "VoxeliaStorage",
                "VoxeliaExecution",
                "VoxeliaImaging",
                "VoxeliaCompression",
                "VoxeliaGeometry",
                "VoxeliaRendering",
                "VoxeliaInteraction",
                "VoxeliaCPU",
                "VoxeliaMetal",
                "VoxeliaPhotorealistic",
            ],
            swiftSettings: [.strictMemorySafety()]
        ),
    ],
    swiftLanguageModes: [.v6]
)
