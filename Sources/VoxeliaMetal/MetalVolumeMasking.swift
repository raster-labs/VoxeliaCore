// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif
import VoxeliaRendering
import VoxeliaSpatial

/// Optional parameters follow crop and clipping rows. Packed mask bytes have
/// independent residency and stay on their original world-space geometry.
enum MetalVolumeMasking {
    static func rows(_ masking: RenderVolumeMasking?, origin: FinitePoint3D) throws -> [SIMD4<Float>] {
        guard let masking else { return [] }
        try MetalVolumeMaskSource(data: masking.data).validateValues()
        guard masking.appearances.count <= 16_777_216 else {
            throw MetalContractError.deviceMaskingNotRepresentable
        }
        let geometry = masking.data.geometry, frame = geometry.frame
        let size = geometry.dimensions
        let stride = UInt32(masking.data.masks[0].storage.count)
        var result = [SIMD4<Float>(Float(masking.visibilityMaskIndex ?? -1),
            masking.visibleOutsideMask ? 1 : 0, Float(masking.appearances.count), Float(bitPattern: stride))]
        result.append(try row(frame.origin.x - origin.x, frame.origin.y - origin.y, frame.origin.z - origin.z, 0))
        result.append(try row(frame.xAxis.x, frame.xAxis.y, frame.xAxis.z, geometry.spacing.x))
        result.append(try row(frame.yAxis.x, frame.yAxis.y, frame.yAxis.z, geometry.spacing.y))
        result.append(try row(frame.zAxis.x, frame.zAxis.y, frame.zAxis.z, geometry.spacing.z))
        result.append(SIMD4(Float(size.x), Float(size.y), Float(size.z), masking.invertsVisibility ? 1 : 0))
        for appearance in masking.appearances {
            try Task.checkCancellation()
            result.append(SIMD4(Float(appearance.maskIndex), 0, 0, 0))
            let value = appearance.value
            result.append(try row(value.red, value.green, value.blue, value.opacity))
        }
        return result
    }

    private static func row(_ x: Double, _ y: Double, _ z: Double, _ w: Double) throws -> SIMD4<Float> {
        let source = [x, y, z, w]
        let packed = SIMD4<Float>(Float(x), Float(y), Float(z), Float(w))
        guard (0..<4).allSatisfy({ packed[$0].isFinite
            && (source[$0] == 0 || abs(packed[$0]) >= Float.leastNormalMagnitude) }) else {
            throw MetalContractError.deviceMaskingNotRepresentable
        }
        return packed
    }
}
