// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import Foundation
import simd
import VoxeliaCore
import VoxeliaGeometry
import VoxeliaImaging
import VoxeliaSpatial

/// Prescription for one iso-surface layer in 3D Surface Rendering (e.g., Bone +500 HU, Skin -300 HU).
public struct VoxeliaIsoSurfaceLayerPrescription: Hashable, Sendable {
    public let name: String
    public let isoValue: Double
    public let colorRGBA: SIMD4<Float>
    public let decimationStride: Int
    public let smoothIterations: Int

    public init(
        name: String = "IsoSurface",
        isoValue: Double,
        colorRGBA: SIMD4<Float> = SIMD4<Float>(0.92, 0.89, 0.82, 1.0),
        decimationStride: Int = 2,
        smoothIterations: Int = 2
    ) throws {
        guard isoValue.isFinite, decimationStride >= 1, decimationStride <= 16,
              smoothIterations >= 0, smoothIterations <= 20 else {
            throw RenderingContractError.nonPositiveCameraExtent
        }
        self.name = name
        self.isoValue = isoValue
        self.colorRGBA = colorRGBA
        self.decimationStride = decimationStride
        self.smoothIterations = smoothIterations
    }

    private init(
        uncheckedName name: String,
        isoValue: Double,
        colorRGBA: SIMD4<Float>,
        decimationStride: Int,
        smoothIterations: Int
    ) {
        self.name = name
        self.isoValue = isoValue
        self.colorRGBA = colorRGBA
        self.decimationStride = decimationStride
        self.smoothIterations = smoothIterations
    }

    public static let ctBoneLayer = VoxeliaIsoSurfaceLayerPrescription(
        uncheckedName: "First Surface (Bone)",
        isoValue: 300.0,
        colorRGBA: SIMD4<Float>(0.95, 0.91, 0.82, 1.0),
        decimationStride: 2,
        smoothIterations: 2
    )

    public static let ctSkinLayer = VoxeliaIsoSurfaceLayerPrescription(
        uncheckedName: "Second Surface (Skin)",
        isoValue: -300.0,
        colorRGBA: SIMD4<Float>(0.92, 0.72, 0.62, 0.45),
        decimationStride: 2,
        smoothIterations: 2
    )
}

/// Deterministic Marching Cubes iso-surface extractor over `NativeScalarVolume`.
public enum ScalarVolumeIsoSurfaceExtractor {
    private struct GridEdgeKey: Hashable {
        let axis: Int
        let x: Int
        let y: Int
        let z: Int
    }

    /// Extracts a 3D triangle mesh at `prescription.isoValue` in the volume's physical LPS world coordinates.
    public static func extract(
        from volume: NativeScalarVolume,
        prescription: VoxeliaIsoSurfaceLayerPrescription,
        clipping: RenderVolumeClipping? = nil
    ) throws -> VoxeliaIsoSurfaceMesh {
        let dims = volume.layout.dimensions
        let stride = max(1, prescription.decimationStride)
        let iso = Float(prescription.isoValue)

        let geometry = volume.geometry
        let origin = SIMD3<Float>(
            Float(geometry.frame.origin.x),
            Float(geometry.frame.origin.y),
            Float(geometry.frame.origin.z)
        )
        let xStep = SIMD3<Float>(
            Float(geometry.frame.xAxis.x * geometry.spacing.x),
            Float(geometry.frame.xAxis.y * geometry.spacing.x),
            Float(geometry.frame.xAxis.z * geometry.spacing.x)
        )
        let yStep = SIMD3<Float>(
            Float(geometry.frame.yAxis.x * geometry.spacing.y),
            Float(geometry.frame.yAxis.y * geometry.spacing.y),
            Float(geometry.frame.yAxis.z * geometry.spacing.y)
        )
        let zStep = SIMD3<Float>(
            Float(geometry.frame.zAxis.x * geometry.spacing.z),
            Float(geometry.frame.zAxis.y * geometry.spacing.z),
            Float(geometry.frame.zAxis.z * geometry.spacing.z)
        )

        let gridX = max(2, (dims.x + stride - 1) / stride)
        let gridY = max(2, (dims.y + stride - 1) / stride)
        let gridZ = max(2, (dims.z + stride - 1) / stride)

        var field = [Float](repeating: -.greatestFiniteMagnitude, count: gridX * gridY * gridZ)
        for gz in 0..<gridZ {
            try Task.checkCancellation()
            let vz = min(dims.z - 1, gz * stride)
            for gy in 0..<gridY {
                let vy = min(dims.y - 1, gy * stride)
                let rowBase = (gz * gridY + gy) * gridX
                for gx in 0..<gridX {
                    let vx = min(dims.x - 1, gx * stride)
                    if let val = try volume.calibratedIncludedValue(x: vx, y: vy, z: vz) {
                        field[rowBase + gx] = Float(val)
                    }
                }
            }
        }

        @inline(__always)
        func scalarAt(_ gx: Int, _ gy: Int, _ gz: Int) -> Float {
            let cx = min(max(gx, 0), gridX - 1)
            let cy = min(max(gy, 0), gridY - 1)
            let cz = min(max(gz, 0), gridZ - 1)
            return field[(cz * gridY + cy) * gridX + cx]
        }

        @inline(__always)
        func worldPos(_ gx: Float, _ gy: Float, _ gz: Float) -> SIMD3<Float> {
            let vx = min(Float(dims.x - 1), gx * Float(stride))
            let vy = min(Float(dims.y - 1), gy * Float(stride))
            let vz = min(Float(dims.z - 1), gz * Float(stride))
            return origin + xStep * vx + yStep * vy + zStep * vz
        }

        @inline(__always)
        func worldNormal(_ gx: Int, _ gy: Int, _ gz: Int) -> SIMD3<Float> {
            let dx = scalarAt(gx - 1, gy, gz) - scalarAt(gx + 1, gy, gz)
            let dy = scalarAt(gx, gy - 1, gz) - scalarAt(gx, gy + 1, gz)
            let dz = scalarAt(gx, gy, gz - 1) - scalarAt(gx, gy, gz + 1)
            let g = xStep * dx + yStep * dy + zStep * dz
            let len = simd_length(g)
            return len > 1e-5 ? (g / len) : SIMD3<Float>(0, 0, 1)
        }

        let cornerOffsets: [(Int, Int, Int)] = [
            (0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0),
            (0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1),
        ]
        let edgeEndpoints: [(Int, Int)] = [
            (0, 1), (1, 2), (2, 3), (3, 0),
            (4, 5), (5, 6), (6, 7), (7, 4),
            (0, 4), (1, 5), (2, 6), (3, 7),
        ]

        var vertices = [VoxeliaIsoSurfaceVertex]()
        var triangles = [VoxeliaIsoSurfaceTriangle]()
        var sharedEdgeVertices: [GridEdgeKey: UInt32] = [:]

        for gz in 0..<(gridZ - 1) {
            try Task.checkCancellation()
            for gy in 0..<(gridY - 1) {
                for gx in 0..<(gridX - 1) {
                    var cubeValues = [Float](repeating: 0, count: 8)
                    var cubeIndex = 0
                    var hasExcluded = false
                    for c in 0..<8 {
                        let off = cornerOffsets[c]
                        let v = scalarAt(gx + off.0, gy + off.1, gz + off.2)
                        if v == -.greatestFiniteMagnitude {
                            hasExcluded = true
                            break
                        }
                        cubeValues[c] = v
                        if v >= iso {
                            cubeIndex |= (1 << c)
                        }
                    }
                    if hasExcluded || cubeIndex == 0 || cubeIndex == 255 {
                        continue
                    }

                    let edgeMask = Self.edgeTable[cubeIndex]
                    if edgeMask == 0 { continue }

                    if let clipping {
                        let centerWorld = worldPos(Float(gx) + 0.5, Float(gy) + 0.5, Float(gz) + 0.5)
                        let pt = try FinitePoint3D(
                            x: Double(centerWorld.x),
                            y: Double(centerWorld.y),
                            z: Double(centerWorld.z)
                        )
                        if try !clipping.contains(pt) {
                            continue
                        }
                    }

                    var edgeVertexIndices = [UInt32](repeating: 0, count: 12)
                    for e in 0..<12 where (edgeMask & (1 << e)) != 0 {
                        let (c0, c1) = edgeEndpoints[e]
                        let o0 = cornerOffsets[c0]
                        let o1 = cornerOffsets[c1]
                        let ax0 = gx + o0.0, ay0 = gy + o0.1, az0 = gz + o0.2
                        let ax1 = gx + o1.0, ay1 = gy + o1.1, az1 = gz + o1.2
                        let edgeAxis = (ax0 != ax1) ? 0 : ((ay0 != ay1) ? 1 : 2)
                        let edgeKey = GridEdgeKey(
                            axis: edgeAxis,
                            x: min(ax0, ax1),
                            y: min(ay0, ay1),
                            z: min(az0, az1)
                        )
                        if let existingIdx = sharedEdgeVertices[edgeKey] {
                            edgeVertexIndices[e] = existingIdx
                            continue
                        }

                        let v0 = cubeValues[c0]
                        let v1 = cubeValues[c1]
                        let denom = v1 - v0
                        let t: Float = abs(denom) > 1e-6 ? min(max((iso - v0) / denom, 0), 1) : 0.5

                        let p0 = worldPos(Float(ax0), Float(ay0), Float(az0))
                        let p1 = worldPos(Float(ax1), Float(ay1), Float(az1))
                        let pos = p0 + (p1 - p0) * t

                        let n0 = worldNormal(ax0, ay0, az0)
                        let n1 = worldNormal(ax1, ay1, az1)
                        let interpN = n0 + (n1 - n0) * t
                        let nLen = simd_length(interpN)
                        let norm = nLen > 1e-6 ? (interpN / nLen) : n0

                        let idx = UInt32(vertices.count)
                        vertices.append(VoxeliaIsoSurfaceVertex(position: pos, normal: norm))
                        sharedEdgeVertices[edgeKey] = idx
                        edgeVertexIndices[e] = idx
                    }

                    let triRow = Self.triangleTable[cubeIndex]
                    var tIdx = 0
                    while tIdx + 2 < triRow.count && triRow[tIdx] != -1 {
                        let e0 = triRow[tIdx]
                        let e1 = triRow[tIdx + 1]
                        let e2 = triRow[tIdx + 2]
                        triangles.append(
                            VoxeliaIsoSurfaceTriangle(
                                i0: edgeVertexIndices[e0],
                                i1: edgeVertexIndices[e1],
                                i2: edgeVertexIndices[e2]
                            )
                        )
                        tIdx += 3
                    }
                }
            }
        }

        let rawMesh = try VoxeliaIsoSurfaceMesh(
            isoValue: prescription.isoValue,
            colorRGBA: prescription.colorRGBA,
            vertices: vertices,
            triangles: triangles
        )
        if prescription.smoothIterations > 0 {
            return try rawMesh.smoothed(iterations: prescription.smoothIterations)
        }
        return rawMesh
    }

    // Standard Lorensen-Cline 256-entry Marching Cubes Edge Table
    private static let edgeTable: [Int] = [
        0x000, 0x109, 0x203, 0x30a, 0x406, 0x50f, 0x605, 0x70c,
        0x80c, 0x905, 0xa0f, 0xb06, 0xc0a, 0xd03, 0xe09, 0xf00,
        0x190, 0x099, 0x393, 0x29a, 0x596, 0x49f, 0x795, 0x69c,
        0x99c, 0x895, 0xb9f, 0xa96, 0xd9a, 0xc93, 0xf99, 0xe90,
        0x230, 0x339, 0x033, 0x13a, 0x636, 0x73f, 0x435, 0x53c,
        0xa3c, 0xb35, 0x83f, 0x936, 0xe3a, 0xf33, 0xc39, 0xd30,
        0x3a0, 0x2a9, 0x1a3, 0x0aa, 0x7a6, 0x6af, 0x5a5, 0x4ac,
        0xbac, 0xaa5, 0x9af, 0x8a6, 0xfaa, 0xea3, 0xda9, 0xca0,
        0x460, 0x569, 0x663, 0x76a, 0x066, 0x16f, 0x265, 0x36c,
        0xc6c, 0xd65, 0xe6f, 0xf66, 0x86a, 0x963, 0xa69, 0xb60,
        0x5f0, 0x4f9, 0x7f3, 0x6fa, 0x1f6, 0x0ff, 0x3f5, 0x2fc,
        0xdfc, 0xcf5, 0xfff, 0xef6, 0x9fa, 0x8f3, 0xbf9, 0xaf0,
        0x650, 0x759, 0x453, 0x55a, 0x256, 0x35f, 0x055, 0x15c,
        0xe5c, 0xf55, 0xc5f, 0xd56, 0xa5a, 0xb53, 0x859, 0x950,
        0x7c0, 0x6c9, 0x5c3, 0x4ca, 0x3c6, 0x2cf, 0x1c5, 0x0cc,
        0xfcc, 0xec5, 0xdcf, 0xcc6, 0xbca, 0xac3, 0x9c9, 0x8c0,
        0x8c0, 0x9c9, 0xac3, 0xbca, 0xcc6, 0xdcf, 0xec5, 0xfcc,
        0x0cc, 0x1c5, 0x2cf, 0x3c6, 0x4ca, 0x5c3, 0x6c9, 0x7c0,
        0x950, 0x859, 0xb53, 0xa5a, 0xd56, 0xc5f, 0xf55, 0xe5c,
        0x15c, 0x055, 0x35f, 0x256, 0x55a, 0x453, 0x759, 0x650,
        0xaf0, 0xbf9, 0x8f3, 0x9fa, 0xef6, 0xfff, 0xcf5, 0xdfc,
        0x2fc, 0x3f5, 0x0ff, 0x1f6, 0x6fa, 0x7f3, 0x4f9, 0x5f0,
        0xb60, 0xa69, 0x963, 0x86a, 0xf66, 0xe6f, 0xd65, 0xc6c,
        0x36c, 0x265, 0x16f, 0x066, 0x76a, 0x663, 0x569, 0x460,
        0xca0, 0xda9, 0xea3, 0xfaa, 0x8a6, 0x9af, 0xaa5, 0xbac,
        0x4ac, 0x5a5, 0x6af, 0x7a6, 0x0aa, 0x1a3, 0x2a9, 0x3a0,
        0xd30, 0xc39, 0xf33, 0xe3a, 0x936, 0x83f, 0xb35, 0xa3c,
        0x53c, 0x435, 0x73f, 0x636, 0x13a, 0x033, 0x339, 0x230,
        0xe90, 0xf99, 0xc93, 0xd9a, 0xa96, 0xb9f, 0x895, 0x99c,
        0x69c, 0x795, 0x49f, 0x596, 0x29a, 0x393, 0x099, 0x190,
        0xf00, 0xe09, 0xd03, 0xc0a, 0xb06, 0xa0f, 0x905, 0x80c,
        0x70c, 0x605, 0x50f, 0x406, 0x30a, 0x203, 0x109, 0x000,
    ]

    // Standard Lorensen-Cline 256-entry Marching Cubes Triangle Table
    private static let triangleTable: [[Int]] = [
        [-1],
        [0, 8, 3, -1],
        [0, 1, 9, -1],
        [1, 8, 3, 9, 8, 1, -1],
        [1, 2, 10, -1],
        [0, 8, 3, 1, 2, 10, -1],
        [9, 2, 10, 0, 2, 9, -1],
        [2, 8, 3, 2, 10, 8, 10, 9, 8, -1],
        [3, 11, 2, -1],
        [0, 11, 2, 8, 11, 0, -1],
        [1, 9, 0, 2, 3, 11, -1],
        [1, 11, 2, 1, 9, 11, 9, 8, 11, -1],
        [3, 10, 1, 11, 10, 3, -1],
        [0, 10, 1, 0, 8, 10, 8, 11, 10, -1],
        [3, 9, 0, 3, 11, 9, 11, 10, 9, -1],
        [9, 8, 10, 10, 8, 11, -1],
        [4, 7, 8, -1],
        [4, 3, 0, 7, 3, 4, -1],
        [0, 1, 9, 8, 4, 7, -1],
        [4, 1, 9, 4, 7, 1, 7, 3, 1, -1],
        [1, 2, 10, 8, 4, 7, -1],
        [3, 4, 7, 3, 0, 4, 1, 2, 10, -1],
        [9, 2, 10, 9, 0, 2, 8, 4, 7, -1],
        [2, 10, 9, 2, 9, 7, 2, 7, 3, 7, 9, 4, -1],
        [8, 4, 7, 3, 11, 2, -1],
        [11, 4, 7, 11, 2, 4, 2, 0, 4, -1],
        [9, 0, 1, 8, 4, 7, 2, 3, 11, -1],
        [4, 7, 11, 9, 4, 11, 9, 11, 2, 9, 2, 1, -1],
        [3, 10, 1, 3, 11, 10, 7, 8, 4, -1],
        [1, 11, 10, 1, 4, 11, 1, 0, 4, 7, 11, 4, -1],
        [4, 7, 8, 9, 0, 11, 9, 11, 10, 11, 0, 3, -1],
        [4, 7, 11, 4, 11, 9, 9, 11, 10, -1],
        [9, 5, 4, -1],
        [9, 5, 4, 0, 8, 3, -1],
        [0, 5, 4, 1, 5, 0, -1],
        [8, 5, 4, 8, 3, 5, 3, 1, 5, -1],
        [1, 2, 10, 9, 5, 4, -1],
        [3, 0, 8, 1, 2, 10, 4, 9, 5, -1],
        [5, 2, 10, 5, 4, 2, 4, 0, 2, -1],
        [2, 10, 5, 3, 2, 5, 3, 5, 4, 3, 4, 8, -1],
        [9, 5, 4, 2, 3, 11, -1],
        [0, 11, 2, 0, 8, 11, 4, 9, 5, -1],
        [0, 5, 4, 0, 1, 5, 2, 3, 11, -1],
        [2, 1, 5, 2, 5, 8, 2, 8, 11, 4, 8, 5, -1],
        [10, 3, 11, 10, 1, 3, 9, 5, 4, -1],
        [4, 9, 5, 0, 8, 1, 8, 10, 1, 8, 11, 10, -1],
        [5, 4, 0, 5, 0, 11, 5, 11, 10, 11, 0, 3, -1],
        [5, 4, 8, 5, 8, 10, 10, 8, 11, -1],
        [9, 7, 8, 5, 7, 9, -1],
        [9, 3, 0, 9, 5, 3, 5, 7, 3, -1],
        [0, 7, 8, 0, 1, 7, 1, 5, 7, -1],
        [1, 5, 3, 3, 5, 7, -1],
        [9, 7, 8, 9, 5, 7, 10, 1, 2, -1],
        [10, 1, 2, 9, 5, 0, 5, 3, 0, 5, 7, 3, -1],
        [8, 0, 2, 8, 2, 5, 8, 5, 7, 10, 5, 2, -1],
        [2, 10, 5, 2, 5, 3, 3, 5, 7, -1],
        [7, 9, 5, 7, 8, 9, 3, 11, 2, -1],
        [9, 5, 7, 9, 7, 2, 9, 2, 0, 2, 7, 11, -1],
        [2, 3, 11, 0, 1, 8, 1, 7, 8, 1, 5, 7, -1],
        [11, 2, 1, 11, 1, 7, 7, 1, 5, -1],
        [9, 5, 8, 8, 5, 7, 10, 1, 3, 10, 3, 11, -1],
        [5, 7, 0, 5, 0, 9, 7, 11, 0, 1, 0, 10, 11, 10, 0, -1],
        [11, 10, 0, 11, 0, 3, 10, 5, 0, 8, 0, 7, 5, 7, 0, -1],
        [11, 10, 5, 7, 11, 5, -1],
        [10, 6, 5, -1],
        [0, 8, 3, 5, 10, 6, -1],
        [9, 0, 1, 5, 10, 6, -1],
        [1, 8, 3, 1, 9, 8, 5, 10, 6, -1],
        [1, 6, 5, 2, 6, 1, -1],
        [1, 6, 5, 1, 2, 6, 3, 0, 8, -1],
        [9, 6, 5, 9, 0, 6, 0, 2, 6, -1],
        [5, 9, 8, 5, 8, 2, 5, 2, 6, 3, 2, 8, -1],
        [2, 3, 11, 10, 6, 5, -1],
        [11, 0, 8, 11, 2, 0, 10, 6, 5, -1],
        [0, 1, 9, 2, 3, 11, 5, 10, 6, -1],
        [5, 10, 6, 1, 9, 2, 9, 11, 2, 9, 8, 11, -1],
        [6, 3, 11, 6, 5, 3, 5, 1, 3, -1],
        [0, 8, 11, 0, 11, 5, 0, 5, 1, 5, 11, 6, -1],
        [3, 11, 6, 0, 3, 6, 0, 6, 5, 0, 5, 9, -1],
        [6, 5, 9, 6, 9, 11, 11, 9, 8, -1],
        [5, 10, 6, 4, 7, 8, -1],
        [4, 3, 0, 4, 7, 3, 6, 5, 10, -1],
        [1, 9, 0, 5, 10, 6, 8, 4, 7, -1],
        [10, 6, 5, 1, 9, 7, 1, 7, 3, 7, 9, 4, -1],
        [6, 1, 2, 6, 5, 1, 4, 7, 8, -1],
        [1, 2, 5, 5, 2, 6, 3, 0, 4, 3, 4, 7, -1],
        [8, 4, 7, 9, 0, 5, 0, 6, 5, 0, 2, 6, -1],
        [7, 3, 9, 7, 9, 4, 3, 2, 9, 5, 9, 6, 2, 6, 9, -1],
        [3, 11, 2, 7, 8, 4, 10, 6, 5, -1],
        [5, 10, 6, 4, 7, 2, 4, 2, 0, 2, 7, 11, -1],
        [0, 1, 9, 4, 7, 8, 2, 3, 11, 5, 10, 6, -1],
        [9, 2, 1, 9, 11, 2, 9, 4, 11, 7, 11, 4, 5, 10, 6, -1],
        [8, 4, 7, 3, 11, 5, 3, 5, 1, 5, 11, 6, -1],
        [5, 1, 11, 5, 11, 6, 1, 0, 11, 7, 11, 4, 0, 4, 11, -1],
        [0, 5, 9, 0, 6, 5, 0, 3, 6, 11, 6, 3, 8, 4, 7, -1],
        [6, 5, 9, 6, 9, 11, 4, 7, 9, 7, 11, 9, -1],
        [10, 4, 9, 6, 4, 10, -1],
        [4, 10, 6, 4, 9, 10, 0, 8, 3, -1],
        [10, 0, 1, 10, 6, 0, 6, 4, 0, -1],
        [8, 3, 1, 8, 1, 6, 8, 6, 4, 6, 1, 10, -1],
        [1, 4, 9, 1, 2, 4, 2, 6, 4, -1],
        [3, 0, 8, 1, 2, 9, 2, 4, 9, 2, 6, 4, -1],
        [0, 2, 4, 4, 2, 6, -1],
        [8, 3, 2, 8, 2, 4, 4, 2, 6, -1],
        [10, 4, 9, 10, 6, 4, 11, 2, 3, -1],
        [0, 8, 2, 2, 8, 11, 4, 9, 10, 4, 10, 6, -1],
        [3, 11, 2, 0, 1, 6, 0, 6, 4, 6, 1, 10, -1],
        [6, 4, 1, 6, 1, 10, 4, 8, 1, 2, 1, 11, 8, 11, 1, -1],
        [9, 6, 4, 9, 3, 6, 9, 1, 3, 11, 6, 3, -1],
        [8, 11, 1, 8, 1, 0, 11, 6, 1, 9, 1, 4, 6, 4, 1, -1],
        [3, 11, 6, 3, 6, 0, 0, 6, 4, -1],
        [6, 4, 8, 11, 6, 8, -1],
        [7, 10, 6, 7, 8, 10, 8, 9, 10, -1],
        [0, 7, 3, 0, 10, 7, 0, 9, 10, 6, 7, 10, -1],
        [10, 6, 7, 1, 10, 7, 1, 7, 8, 1, 8, 0, -1],
        [10, 6, 7, 10, 7, 1, 1, 7, 3, -1],
        [1, 2, 6, 1, 6, 8, 1, 8, 9, 8, 6, 7, -1],
        [2, 6, 9, 2, 9, 1, 6, 7, 9, 0, 9, 3, 7, 3, 9, -1],
        [7, 8, 0, 7, 0, 6, 6, 0, 2, -1],
        [7, 3, 2, 6, 7, 2, -1],
        [2, 3, 11, 10, 6, 8, 10, 8, 9, 8, 6, 7, -1],
        [2, 0, 7, 2, 7, 11, 0, 9, 7, 6, 7, 10, 9, 10, 7, -1],
        [1, 8, 0, 1, 7, 8, 1, 10, 7, 6, 7, 10, 2, 3, 11, -1],
        [11, 2, 1, 11, 1, 7, 10, 6, 1, 6, 7, 1, -1],
        [8, 9, 6, 8, 6, 7, 9, 1, 6, 11, 6, 3, 1, 3, 6, -1],
        [0, 9, 1, 11, 6, 7, -1],
        [7, 8, 0, 7, 0, 6, 3, 11, 0, 11, 6, 0, -1],
        [7, 11, 6, -1],
        [7, 6, 11, -1],
        [3, 0, 8, 11, 7, 6, -1],
        [0, 1, 9, 11, 7, 6, -1],
        [8, 1, 9, 8, 3, 1, 11, 7, 6, -1],
        [10, 1, 2, 6, 11, 7, -1],
        [1, 2, 10, 3, 0, 8, 6, 11, 7, -1],
        [2, 9, 0, 2, 10, 9, 6, 11, 7, -1],
        [6, 11, 7, 2, 10, 3, 10, 8, 3, 10, 9, 8, -1],
        [7, 2, 3, 6, 2, 7, -1],
        [7, 0, 8, 7, 6, 0, 6, 2, 0, -1],
        [2, 7, 6, 2, 3, 7, 0, 1, 9, -1],
        [1, 6, 2, 1, 8, 6, 1, 9, 8, 8, 7, 6, -1],
        [10, 7, 6, 10, 1, 7, 1, 3, 7, -1],
        [10, 7, 6, 1, 7, 10, 1, 8, 7, 1, 0, 8, -1],
        [0, 3, 7, 0, 7, 10, 0, 10, 9, 6, 10, 7, -1],
        [7, 6, 10, 7, 10, 8, 8, 10, 9, -1],
        [6, 8, 4, 11, 8, 6, -1],
        [3, 6, 11, 3, 0, 6, 0, 4, 6, -1],
        [8, 6, 11, 8, 4, 6, 9, 0, 1, -1],
        [9, 4, 6, 9, 6, 3, 9, 3, 1, 11, 3, 6, -1],
        [6, 8, 4, 6, 11, 8, 2, 10, 1, -1],
        [1, 2, 10, 3, 0, 11, 0, 6, 11, 0, 4, 6, -1],
        [4, 11, 8, 4, 6, 11, 0, 2, 9, 2, 10, 9, -1],
        [10, 9, 3, 10, 3, 2, 9, 4, 3, 11, 3, 6, 4, 6, 3, -1],
        [8, 2, 3, 8, 4, 2, 4, 6, 2, -1],
        [0, 4, 2, 4, 6, 2, -1],
        [1, 9, 0, 2, 3, 4, 2, 4, 6, 4, 3, 8, -1],
        [1, 9, 4, 1, 4, 2, 2, 4, 6, -1],
        [8, 1, 3, 8, 6, 1, 8, 4, 6, 6, 10, 1, -1],
        [10, 1, 0, 10, 0, 6, 6, 0, 4, -1],
        [4, 6, 3, 4, 3, 8, 6, 10, 3, 0, 3, 9, 10, 9, 3, -1],
        [10, 9, 4, 6, 10, 4, -1],
        [4, 9, 5, 7, 6, 11, -1],
        [0, 8, 3, 4, 9, 5, 11, 7, 6, -1],
        [5, 0, 1, 5, 4, 0, 7, 6, 11, -1],
        [11, 7, 6, 8, 3, 4, 3, 5, 4, 3, 1, 5, -1],
        [9, 5, 4, 10, 1, 2, 7, 6, 11, -1],
        [6, 11, 7, 1, 2, 10, 0, 8, 3, 4, 9, 5, -1],
        [7, 6, 11, 5, 4, 10, 4, 2, 10, 4, 0, 2, -1],
        [3, 4, 8, 3, 5, 4, 3, 2, 5, 10, 5, 2, 11, 7, 6, -1],
        [7, 2, 3, 7, 6, 2, 5, 4, 9, -1],
        [9, 5, 4, 0, 8, 6, 0, 6, 2, 6, 8, 7, -1],
        [3, 6, 2, 3, 7, 6, 1, 5, 0, 5, 4, 0, -1],
        [6, 2, 8, 6, 8, 7, 2, 1, 8, 4, 8, 5, 1, 5, 8, -1],
        [9, 5, 4, 10, 1, 6, 1, 7, 6, 1, 3, 7, -1],
        [1, 6, 10, 1, 7, 6, 1, 0, 7, 8, 7, 0, 9, 5, 4, -1],
        [4, 0, 10, 4, 10, 5, 0, 3, 10, 6, 10, 7, 3, 7, 10, -1],
        [7, 6, 10, 7, 10, 8, 5, 4, 10, 4, 8, 10, -1],
        [6, 9, 5, 6, 11, 9, 11, 8, 9, -1],
        [3, 6, 11, 0, 6, 3, 0, 5, 6, 0, 9, 5, -1],
        [0, 11, 8, 0, 5, 11, 0, 1, 5, 5, 6, 11, -1],
        [6, 11, 3, 6, 3, 5, 5, 3, 1, -1],
        [1, 2, 10, 9, 5, 11, 9, 11, 8, 11, 5, 6, -1],
        [0, 11, 3, 0, 6, 11, 0, 9, 6, 5, 6, 9, 1, 2, 10, -1],
        [11, 8, 5, 11, 5, 6, 8, 0, 5, 10, 5, 2, 0, 2, 5, -1],
        [6, 11, 3, 6, 3, 5, 2, 10, 3, 10, 5, 3, -1],
        [5, 8, 9, 5, 2, 8, 5, 6, 2, 3, 8, 2, -1],
        [9, 5, 6, 9, 6, 0, 0, 6, 2, -1],
        [1, 5, 8, 1, 8, 0, 5, 6, 8, 3, 8, 2, 6, 2, 8, -1],
        [1, 5, 6, 2, 1, 6, -1],
        [1, 3, 6, 1, 6, 10, 3, 8, 6, 5, 6, 9, 8, 9, 6, -1],
        [10, 1, 0, 10, 0, 6, 9, 5, 0, 5, 6, 0, -1],
        [0, 3, 8, 5, 6, 10, -1],
        [10, 5, 6, -1],
        [11, 5, 10, 7, 5, 11, -1],
        [11, 5, 10, 11, 7, 5, 8, 3, 0, -1],
        [5, 11, 7, 5, 10, 11, 1, 9, 0, -1],
        [10, 7, 5, 10, 11, 7, 9, 8, 1, 8, 3, 1, -1],
        [11, 1, 2, 11, 7, 1, 7, 5, 1, -1],
        [0, 8, 3, 1, 2, 7, 1, 7, 5, 7, 2, 11, -1],
        [9, 7, 5, 9, 2, 7, 9, 0, 2, 2, 11, 7, -1],
        [7, 5, 2, 7, 2, 11, 5, 9, 2, 3, 2, 8, 9, 8, 2, -1],
        [2, 5, 10, 2, 3, 5, 3, 7, 5, -1],
        [8, 2, 0, 8, 5, 2, 8, 7, 5, 10, 2, 5, -1],
        [9, 0, 1, 5, 10, 3, 5, 3, 7, 3, 10, 2, -1],
        [9, 8, 2, 9, 2, 1, 8, 7, 2, 10, 2, 5, 7, 5, 2, -1],
        [1, 3, 5, 3, 7, 5, -1],
        [0, 8, 7, 0, 7, 1, 1, 7, 5, -1],
        [9, 0, 3, 9, 3, 5, 5, 3, 7, -1],
        [9, 8, 7, 5, 9, 7, -1],
        [5, 8, 4, 5, 10, 8, 10, 11, 8, -1],
        [5, 0, 4, 5, 11, 0, 5, 10, 11, 11, 3, 0, -1],
        [0, 1, 9, 8, 4, 10, 8, 10, 11, 10, 4, 5, -1],
        [10, 11, 4, 10, 4, 5, 11, 3, 4, 9, 4, 1, 3, 1, 4, -1],
        [2, 5, 1, 2, 8, 5, 2, 11, 8, 4, 5, 8, -1],
        [0, 4, 11, 0, 11, 3, 4, 5, 11, 2, 11, 1, 5, 1, 11, -1],
        [0, 2, 5, 0, 5, 9, 2, 11, 5, 4, 5, 8, 11, 8, 5, -1],
        [9, 4, 5, 2, 11, 3, -1],
        [2, 5, 10, 3, 5, 2, 3, 4, 5, 3, 8, 4, -1],
        [5, 10, 2, 5, 2, 4, 4, 2, 0, -1],
        [3, 10, 2, 3, 5, 10, 3, 8, 5, 4, 5, 8, 0, 1, 9, -1],
        [5, 10, 2, 5, 2, 4, 1, 9, 2, 9, 4, 2, -1],
        [8, 4, 5, 8, 5, 3, 3, 5, 1, -1],
        [0, 4, 5, 1, 0, 5, -1],
        [8, 4, 5, 8, 5, 3, 9, 0, 5, 0, 3, 5, -1],
        [9, 4, 5, -1],
        [4, 11, 7, 4, 9, 11, 9, 10, 11, -1],
        [0, 8, 3, 4, 9, 7, 9, 11, 7, 9, 10, 11, -1],
        [1, 10, 11, 1, 11, 4, 1, 4, 0, 7, 4, 11, -1],
        [3, 1, 4, 3, 4, 8, 1, 10, 4, 7, 4, 11, 10, 11, 4, -1],
        [4, 11, 7, 9, 11, 4, 9, 2, 11, 9, 1, 2, -1],
        [9, 7, 4, 9, 11, 7, 9, 1, 11, 2, 11, 1, 0, 8, 3, -1],
        [11, 7, 4, 11, 4, 2, 2, 4, 0, -1],
        [11, 7, 4, 11, 4, 2, 8, 3, 4, 3, 2, 4, -1],
        [2, 9, 10, 2, 7, 9, 2, 3, 7, 7, 4, 9, -1],
        [9, 10, 7, 9, 7, 4, 10, 2, 7, 8, 7, 0, 2, 0, 7, -1],
        [3, 7, 10, 3, 10, 2, 7, 4, 10, 1, 10, 0, 4, 0, 10, -1],
        [1, 10, 2, 8, 7, 4, -1],
        [4, 9, 1, 4, 1, 7, 7, 1, 3, -1],
        [4, 9, 1, 4, 1, 7, 0, 8, 1, 8, 7, 1, -1],
        [4, 0, 3, 7, 4, 3, -1],
        [4, 8, 7, -1],
        [9, 10, 8, 10, 11, 8, -1],
        [3, 0, 9, 3, 9, 11, 11, 9, 10, -1],
        [0, 1, 10, 0, 10, 8, 8, 10, 11, -1],
        [3, 1, 10, 11, 3, 10, -1],
        [1, 2, 11, 1, 11, 9, 9, 11, 8, -1],
        [3, 0, 9, 3, 9, 11, 1, 2, 9, 2, 11, 9, -1],
        [0, 2, 11, 8, 0, 11, -1],
        [3, 2, 11, -1],
        [2, 3, 8, 2, 8, 10, 10, 8, 9, -1],
        [9, 10, 2, 0, 9, 2, -1],
        [2, 3, 8, 2, 8, 10, 0, 1, 8, 1, 10, 8, -1],
        [1, 10, 2, -1],
        [1, 3, 8, 9, 1, 8, -1],
        [0, 9, 1, -1],
        [0, 3, 8, -1],
        [-1],
    ]
}
