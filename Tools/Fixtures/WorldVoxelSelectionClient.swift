// SPDX-License-Identifier: MIT
import VoxeliaImaging
import VoxeliaSpatial

// Typechecked with a different Swift package name and without @testable import.
// Medical authenticates the source and applies segment/seed policy separately.
public func locateSeed(in sampler: ScalarVolumeSampler, at point: FinitePoint3D) -> ScalarNearestVoxelIndices {
    sampler.nearestVoxelIndices(atWorldPoint: point)
}
