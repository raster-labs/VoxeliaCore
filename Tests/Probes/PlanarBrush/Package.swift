// swift-tools-version: 6.2
// SPDX-License-Identifier: MIT
import PackageDescription

let package = Package(
    name: "PlanarBrushProbe",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "VoxeliaCore", path: "../../..")],
    targets: [.executableTarget(name: "PlanarBrushProbe", dependencies: [
        .product(name: "VoxeliaSpatial", package: "VoxeliaCore"),
        .product(name: "VoxeliaImaging", package: "VoxeliaCore")
    ])])
