// SPDX-License-Identifier: MIT
import VoxeliaImaging
import VoxeliaSpatial

let geometry = try VoxelCenterGeometry(dimensions: .init(x: 5, y: 3, z: 1),
    origin: .init(x: 0, y: 0, z: 0), xDirection: .init(x: 1, y: 0, z: 0),
    yDirection: .init(x: 0, y: 1, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
    spacing: .init(x: 1, y: 1, z: 1))
let stroke = try PlanarVoxelBrushStroke(frame: geometry.frame,
    points: [.init(x: 0, y: 0), .init(x: 4, y: 0)], radius: 1, halfDepth: 0, maximumPointCount: 2)
let edits = try stroke.assignments(in: geometry, included: true, maximumTests: 15, maximumEdits: 10)
precondition(edits.count == 10)
precondition(edits.map(\.voxel) == (0..<10).map { .init(x: $0 % 5, y: $0 / 5, z: 0) })
precondition(edits.allSatisfy(\.included))
do {
    _ = try stroke.assignments(in: geometry, included: true, maximumTests: 14, maximumEdits: 10)
    preconditionFailure("work limit accepted")
} catch PlanarVoxelBrushError.workLimitExceeded {}
print("Public planar brush client: passed")
