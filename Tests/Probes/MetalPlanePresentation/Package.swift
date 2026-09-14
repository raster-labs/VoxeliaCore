// swift-tools-version: 6.2
// SPDX-License-Identifier: MIT
import PackageDescription

let package = Package(
  name: "MetalPlanePresentationProbe",
  platforms: [.macOS(.v15)],
  dependencies: [.package(name: "VoxeliaCore", path: "../../..")],
  targets: [.executableTarget(name: "MetalPlanePresentationProbe", dependencies: [
    .product(name: "VoxeliaCore", package: "VoxeliaCore"),
    .product(name: "VoxeliaSpatial", package: "VoxeliaCore"),
    .product(name: "VoxeliaImaging", package: "VoxeliaCore"),
    .product(name: "VoxeliaStorage", package: "VoxeliaCore"),
    .product(name: "VoxeliaRendering", package: "VoxeliaCore"),
    .product(name: "VoxeliaExecution", package: "VoxeliaCore"),
    .product(name: "VoxeliaMetal", package: "VoxeliaCore"),
  ])])
