// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

import VoxeliaImaging

/// Optional rows follow the ten established parameter rows. The absent region
/// keeps the exact previous allocation shape, flags and shader read bounds.
enum MetalVoxelRegion {
    static func rows(_ region: VoxelRegion3D?) throws -> [SIMD4<Float>] {
        guard let region else { return [] }
        let low = SIMD4<Float>(Float(region.minimum.x), Float(region.minimum.y), Float(region.minimum.z), 0)
        let high = SIMD4<Float>(Float(region.maximum.x), Float(region.maximum.y), Float(region.maximum.z), 0)
        guard (0..<3).allSatisfy({ low[$0].isFinite && high[$0].isFinite && low[$0] < high[$0] }) else {
            throw MetalContractError.deviceRegionNotRepresentable
        }
        return [low, high]
    }
}
