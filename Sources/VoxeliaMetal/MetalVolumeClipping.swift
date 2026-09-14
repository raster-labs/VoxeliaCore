// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

import VoxeliaRendering
import VoxeliaSpatial

/// Optional bounded rows follow the established vectors and optional region.
/// Positions are relative to the volume origin, keeping the selection fixed in
/// world space while avoiding a second subtraction of large absolute origins.
enum MetalVolumeClipping {
    static func rows(_ clipping: RenderVolumeClipping?, origin: FinitePoint3D) throws -> [SIMD4<Float>] {
        guard let clipping else { return [] }
        var result = [SIMD4<Float>(Float(clipping.halfSpaces.count), Float(clipping.prisms.count), 0, 0)]
        for plane in clipping.halfSpaces {
            result.append(try position(plane.point, relativeTo: origin, w: plane.boundaryTolerance))
            result.append(try row(plane.normal.x, plane.normal.y, plane.normal.z, plane.keepsPositive ? 1 : 0))
        }
        for prism in clipping.prisms {
            let polygon = prism.polygon
            let vertices = try polygon.vertices.map { try row($0.x, $0.y, 0, 0) }
            // Revalidate after device quantization: finite conversion alone can
            // collapse an edge, erase area or create a self-intersection.
            do {
                _ = try SimplePolygon2D(vertices: vertices.map {
                    try FinitePoint2D(x: Double($0.x), y: Double($0.y))
                }, maximumVertexCount: RenderVolumeClipping.maximumVerticesPerPrism,
                   boundaryTolerance: Double(Float(polygon.boundaryTolerance)))
            } catch { throw MetalContractError.deviceClippingNotRepresentable }
            for index in vertices.indices {
                let a = vertices[index], b = vertices[(index + 1) % vertices.count]
                guard deviceComponent(b.x - a.x), deviceComponent(b.y - a.y) else {
                    throw MetalContractError.deviceClippingNotRepresentable
                }
            }
            let frame = prism.frame
            result.append(try position(frame.origin, relativeTo: origin, w: Double(vertices.count)))
            result.append(try row(frame.xAxis.x, frame.xAxis.y, frame.xAxis.z, prism.removesInside ? 1 : 0))
            result.append(try row(frame.yAxis.x, frame.yAxis.y, frame.yAxis.z, polygon.boundaryTolerance))
            result += vertices
        }
        return result
    }

    private static func position(_ point: FinitePoint3D, relativeTo origin: FinitePoint3D,
                                 w: Double) throws -> SIMD4<Float> {
        try row(point.x - origin.x, point.y - origin.y, point.z - origin.z, w)
    }

    // Admit normal values and exact zero only. A subnormal coordinate or edge
    // must not depend on device flush-to-zero behavior for its retained side.
    private static func deviceComponent(_ value: Float) -> Bool {
        value.isFinite && (value == 0 || abs(value) >= Float.leastNormalMagnitude)
    }

    private static func row(_ x: Double, _ y: Double, _ z: Double, _ w: Double) throws -> SIMD4<Float> {
        let packed = SIMD4<Float>(Float(x), Float(y), Float(z), Float(w))
        let source = [x, y, z, w]
        guard (0..<4).allSatisfy({ deviceComponent(packed[$0]) && (source[$0] == 0 || packed[$0] != 0) }) else {
            throw MetalContractError.deviceClippingNotRepresentable
        }
        return packed
    }
}
