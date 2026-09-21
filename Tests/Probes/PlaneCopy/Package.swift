// swift-tools-version: 6.2
// SPDX-License-Identifier: MIT
import PackageDescription

let package = Package(
    name: "PlaneCopyProbe",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "VoxeliaCore", path: "../../..")],
    targets: [.executableTarget(name: "PlaneCopyProbe", dependencies: [
        .product(name: "VoxeliaCore", package: "VoxeliaCore"),
        .product(name: "VoxeliaSpatial", package: "VoxeliaCore"),
        .product(name: "VoxeliaStorage", package: "VoxeliaCore"),
        .product(name: "VoxeliaImaging", package: "VoxeliaCore")
    ])])
