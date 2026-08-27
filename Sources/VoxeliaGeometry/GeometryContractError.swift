// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaGeometry supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaGeometry requires Apple Silicon ARM64.")
#endif

public enum GeometryAxis: String, CaseIterable, Hashable, Sendable {
    case x
    case y
    case z
}

public enum GeometryContractError: Error, Equatable, Sendable {
    case nonPositiveRayLength(Double)
    case distanceOutsideRay(distance: Double, length: Double)
    case invertedBounds(axis: GeometryAxis)
    case emptyParallelRayBundle
    case rayDirectionMismatch(index: Int)
}
