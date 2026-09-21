// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore probes support Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaCore probes require Apple Silicon ARM64.")
#endif
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

let geometry = try VoxelCenterGeometry(dimensions: .init(x: 3, y: 2, z: 2),
    origin: .init(x: 0, y: 0, z: 0), xDirection: .init(x: 1, y: 0, z: 0),
    yDirection: .init(x: 0, y: 1, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
    spacing: .init(x: 1, y: 2, z: 3))
let source = try BinaryVoxelMask(
    packedBits: .init(adopting: [0xc5, 0x0f], budget: .init(maximumBytes: 2)),
    geometry: geometry, sourceIdentity: .init(
        domain: VoxeliaDigestDomain("voxelia.test.plane-copy.public.v1"), canonicalPayload: [1]))
let request = BinaryMaskPlaneCopy(axis: .z, sourceIndex: 0, destinationIndices: [1])
let result = try source.copyingPlane(request, maximumPlanes: 1, maximumVoxelAssignments: 6,
                                    budget: .init(maximumBytes: 2))
// Source plane bits 000101 replace the all-set destination across a byte boundary.
let firstByte = try result.storage.byte(at: 0)
let secondByte = try result.storage.byte(at: 1)
let originalByte = try source.storage.byte(at: 1)
precondition(firstByte == 0x45 && secondByte == 0x01 && originalByte == 0x0f)
precondition(result.geometry == source.geometry && result.selectedVoxelCount == 4)
do {
    _ = try source.copyingPlane(request, maximumPlanes: 1, maximumVoxelAssignments: 5,
                               budget: .init(maximumBytes: 2))
    preconditionFailure("assignment limit accepted")
} catch BinaryMaskPlaneCopyError.assignmentLimitExceeded {}
print("Public exact plane-copy client: passed")
