// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaGeometry supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaGeometry requires Apple Silicon ARM64.")
#endif

import Foundation
import simd
import VoxeliaCore
import VoxeliaSpatial

/// One oriented vertex of an extracted 3D iso-surface mesh in world coordinates (mm).
public struct VoxeliaIsoSurfaceVertex: Hashable, Sendable {
    public var position: SIMD3<Float>
    public var normal: SIMD3<Float>

    public init(position: SIMD3<Float>, normal: SIMD3<Float>) {
        self.position = position
        self.normal = normal
    }
}

/// One indexed triangle of an extracted 3D iso-surface mesh.
public struct VoxeliaIsoSurfaceTriangle: Hashable, Sendable {
    public let i0: UInt32
    public let i1: UInt32
    public let i2: UInt32

    public init(i0: UInt32, i1: UInt32, i2: UInt32) {
        self.i0 = i0
        self.i1 = i1
        self.i2 = i2
    }
}

/// Extracted 3D iso-surface mesh with deterministic STL export support.
public struct VoxeliaIsoSurfaceMesh: Hashable, Sendable {
    public let isoValue: Double
    public let colorRGBA: SIMD4<Float>
    public let vertices: [VoxeliaIsoSurfaceVertex]
    public let triangles: [VoxeliaIsoSurfaceTriangle]
    public let contentIdentity: VoxeliaDigest

    public var vertexCount: Int { vertices.count }
    public var triangleCount: Int { triangles.count }

    public init(
        isoValue: Double,
        colorRGBA: SIMD4<Float> = SIMD4<Float>(0.92, 0.89, 0.82, 1.0),
        vertices: [VoxeliaIsoSurfaceVertex],
        triangles: [VoxeliaIsoSurfaceTriangle]
    ) throws {
        guard isoValue.isFinite else {
            throw CoreContractError.nonFiniteCanonicalScalar
        }
        let vCount = UInt32(vertices.count)
        for tri in triangles {
            guard tri.i0 < vCount, tri.i1 < vCount, tri.i2 < vCount else {
                throw CoreContractError.nonFiniteCanonicalScalar
            }
        }
        self.isoValue = isoValue
        self.colorRGBA = colorRGBA
        self.vertices = vertices
        self.triangles = triangles

        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.geometry.isosurface-mesh.v1")
        )
        try encoder.append(isoValue)
        encoder.append(UInt64(vertices.count))
        encoder.append(UInt64(triangles.count))
        for channel in [colorRGBA.x, colorRGBA.y, colorRGBA.z, colorRGBA.w] {
            try encoder.append(Double(channel))
        }
        for vertex in vertices {
            encoder.append(UInt32(vertex.position.x.bitPattern))
            encoder.append(UInt32(vertex.position.y.bitPattern))
            encoder.append(UInt32(vertex.position.z.bitPattern))
            encoder.append(UInt32(vertex.normal.x.bitPattern))
            encoder.append(UInt32(vertex.normal.y.bitPattern))
            encoder.append(UInt32(vertex.normal.z.bitPattern))
        }
        contentIdentity = encoder.finalize()
    }

    /// Applies Laplacian-Taubin non-shrinking smoothing to the mesh positions and recomputes normals.
    public func smoothed(iterations: Int, lambda: Float = 0.5, mu: Float = -0.53) throws -> VoxeliaIsoSurfaceMesh {
        guard iterations > 0, !vertices.isEmpty, !triangles.isEmpty else { return self }
        var currentVertices = vertices
        var adjacency = [[Int]](repeating: [], count: currentVertices.count)
        for tri in triangles {
            let a = Int(tri.i0), b = Int(tri.i1), c = Int(tri.i2)
            guard a < currentVertices.count, b < currentVertices.count, c < currentVertices.count else { continue }
            adjacency[a].append(b); adjacency[a].append(c)
            adjacency[b].append(a); adjacency[b].append(c)
            adjacency[c].append(a); adjacency[c].append(b)
        }

        func step(factor: Float, input: [VoxeliaIsoSurfaceVertex]) -> [VoxeliaIsoSurfaceVertex] {
            var next = input
            for i in input.indices {
                let neighbors = adjacency[i]
                guard !neighbors.isEmpty else { continue }
                var sum = SIMD3<Float>.zero
                for n in neighbors {
                    sum += input[n].position
                }
                let avg = sum / Float(neighbors.count)
                let delta = avg - input[i].position
                next[i].position = input[i].position + factor * delta
            }
            return next
        }

        for _ in 0..<iterations {
            currentVertices = step(factor: lambda, input: currentVertices)
            currentVertices = step(factor: mu, input: currentVertices)
        }

        // Recompute vertex normals from face normals
        var accumNormals = [SIMD3<Float>](repeating: .zero, count: currentVertices.count)
        for tri in triangles {
            let a = Int(tri.i0), b = Int(tri.i1), c = Int(tri.i2)
            guard a < currentVertices.count, b < currentVertices.count, c < currentVertices.count else { continue }
            let e1 = currentVertices[b].position - currentVertices[a].position
            let e2 = currentVertices[c].position - currentVertices[a].position
            let fn = simd_cross(e1, e2)
            accumNormals[a] += fn
            accumNormals[b] += fn
            accumNormals[c] += fn
        }
        for i in currentVertices.indices {
            let len = simd_length(accumNormals[i])
            if len > 1e-6 {
                currentVertices[i].normal = accumNormals[i] / len
            }
        }
        return try VoxeliaIsoSurfaceMesh(
            isoValue: isoValue,
            colorRGBA: colorRGBA,
            vertices: currentVertices,
            triangles: triangles
        )
    }

    /// Exports the mesh in standard Binary STL format (80-byte header + UInt32 count + 50-byte records).
    public func exportBinarySTL(header: String = "VoxeliaCore IsoSurface Binary STL") -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(84 + triangles.count * 50)
        let headerUTF8 = Array(header.utf8.prefix(80))
        bytes.append(contentsOf: headerUTF8)
        if headerUTF8.count < 80 {
            bytes.append(contentsOf: repeatElement(UInt8(0x20), count: 80 - headerUTF8.count))
        }
        func appendUInt32LE(_ value: UInt32) {
            let le = value.littleEndian
            bytes.append(UInt8(truncatingIfNeeded: le))
            bytes.append(UInt8(truncatingIfNeeded: le >> 8))
            bytes.append(UInt8(truncatingIfNeeded: le >> 16))
            bytes.append(UInt8(truncatingIfNeeded: le >> 24))
        }
        func appendFloat32LE(_ value: Float) {
            appendUInt32LE(value.bitPattern)
        }
        func appendVEC3(_ v: SIMD3<Float>) {
            appendFloat32LE(v.x)
            appendFloat32LE(v.y)
            appendFloat32LE(v.z)
        }
        let validTriangles = triangles.filter {
            Int($0.i0) < vertices.count && Int($0.i1) < vertices.count && Int($0.i2) < vertices.count
        }
        appendUInt32LE(UInt32(clamping: validTriangles.count))
        for tri in validTriangles {
            let v0 = vertices[Int(tri.i0)]
            let v1 = vertices[Int(tri.i1)]
            let v2 = vertices[Int(tri.i2)]
            let avgNormal = v0.normal + v1.normal + v2.normal
            let nLen = simd_length(avgNormal)
            let faceNormal = nLen > 1e-6 ? (avgNormal / nLen) : SIMD3<Float>(0, 0, 1)
            appendVEC3(faceNormal)
            appendVEC3(v0.position)
            appendVEC3(v1.position)
            appendVEC3(v2.position)
            bytes.append(0)
            bytes.append(0)
        }
        return bytes
    }

    /// Exports the mesh in ASCII STL format.
    public func exportASCIISTL(solidName: String = "VoxeliaIsoSurface") -> String {
        let sanitized = solidName.replacingOccurrences(of: " ", with: "_")
        var lines = ["solid \(sanitized)"]
        lines.reserveCapacity(triangles.count * 7 + 2)
        for tri in triangles {
            guard Int(tri.i0) < vertices.count, Int(tri.i1) < vertices.count, Int(tri.i2) < vertices.count else {
                continue
            }
            let v0 = vertices[Int(tri.i0)]
            let v1 = vertices[Int(tri.i1)]
            let v2 = vertices[Int(tri.i2)]
            let avgNormal = v0.normal + v1.normal + v2.normal
            let nLen = simd_length(avgNormal)
            let n = nLen > 1e-6 ? (avgNormal / nLen) : SIMD3<Float>(0, 0, 1)
            lines.append("  facet normal \(n.x) \(n.y) \(n.z)")
            lines.append("    outer loop")
            lines.append("      vertex \(v0.position.x) \(v0.position.y) \(v0.position.z)")
            lines.append("      vertex \(v1.position.x) \(v1.position.y) \(v1.position.z)")
            lines.append("      vertex \(v2.position.x) \(v2.position.y) \(v2.position.z)")
            lines.append("    endloop")
            lines.append("  endfacet")
        }
        lines.append("endsolid \(sanitized)")
        return lines.joined(separator: "\n")
    }
}
