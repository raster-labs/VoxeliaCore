// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaGeometry
import VoxeliaImaging
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Voxelia 3D Rendering & Geometry Extensions Tests")
struct Voxelia3DExtensionsTests {
    @Test("Zero-copy CanonicalDigestEncoder produces deterministic SHA-256")
    func canonicalDigestZeroCopy() throws {
        let domain = try VoxeliaDigestDomain("voxelia.test.zero-copy.v1")
        let payload = Array(0..<255).map(UInt8.init)
        let id1 = VoxeliaOpaqueIdentity(domain: domain, canonicalPayload: payload)
        let id2 = VoxeliaOpaqueIdentity(domain: domain, canonicalPayload: payload)
        #expect(id1.digest == id2.digest)
        #expect(id1.digest.hex.count == 64)
    }

    @Test("PerspectiveRenderCamera generates valid frustum rays and transforms")
    func perspectiveCameraRaysAndNavigation() throws {
        let camera = try PerspectiveRenderCamera(
            origin: FinitePoint3D(x: 0, y: 0, z: -100),
            columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
            rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
            viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
            verticalFieldOfViewRadians: .pi / 3.0,
            nearClipDistance: 1.0,
            farClipDistance: 300.0
        )
        let viewport = try RenderViewport(columns: 16, rows: 16)
        let bundle = try camera.rayBundle(viewport: viewport)
        #expect(bundle.rays.count == 256)

        let moved = try camera.translated(forward: 10.0, right: 2.0, up: -1.0)
        #expect(abs(moved.origin.z - (-90.0)) < 1e-6)
        #expect(abs(moved.origin.x - 2.0) < 1e-6)

        let rotated = try moved.rotated(yawRadians: 0.1, pitchRadians: -0.05, rollRadians: 0.02)
        let parallel = try rotated.equivalentParallelCamera(focalDistance: 100.0, viewport: viewport)
        #expect(parallel.depth == 299.0)
    }

    @Test("ScalarVolumeIsoSurfaceExtractor extracts Marching Cubes mesh and exports STL")
    func marchingCubesIsoSurfaceAndSTL() throws {
        let dims = try VolumeDimensions(x: 12, y: 12, z: 12)
        var bytes = [UInt8]()
        bytes.reserveCapacity(dims.voxelCount * 2)
        for z in 0..<dims.z {
            for y in 0..<dims.y {
                for x in 0..<dims.x {
                    let dx = Double(x) - 5.5
                    let dy = Double(y) - 5.5
                    let dz = Double(z) - 5.5
                    let distSq = dx * dx + dy * dy + dz * dz
                    let hu: Int16 = distSq <= 12.0 ? 500 : -500
                    let raw = UInt16(bitPattern: hu &+ 1024)
                    bytes.append(UInt8(truncatingIfNeeded: raw))
                    bytes.append(UInt8(truncatingIfNeeded: raw >> 8))
                }
            }
        }
        let storage = try ImmutableByteStorage(
            adopting: bytes,
            budget: ByteStorageBudget(maximumBytes: bytes.count)
        )
        let layout = try ContiguousVolumeLayout(
            dimensions: dims,
            encoding: .unsignedInteger16,
            components: [.scalar]
        )
        let volume = try NativeScalarVolume(
            storage: storage,
            layout: layout,
            byteOrder: .littleEndian,
            significantBits: SignificantBitLayout(bitsStored: 16, highBit: 15, allocatedBits: 16),
            calibration: LinearCalibration(slope: 1.0, intercept: -1024.0),
            polarity: .lowValuesDark,
            geometry: VoxelCenterGeometry(
                dimensions: dims,
                origin: FinitePoint3D(x: 0, y: 0, z: 0),
                xDirection: UnitVector3D(x: 1, y: 0, z: 0),
                yDirection: UnitVector3D(x: 0, y: 1, z: 0),
                zDirection: UnitVector3D(x: 0, y: 0, z: 1),
                spacing: VoxelSpacing3D(x: 1.0, y: 1.0, z: 1.0),
                requiring: .rightHanded
            ),
            sourceIdentity: VoxeliaOpaqueIdentity(
                domain: VoxeliaDigestDomain("voxelia.test.mc-volume.v1"),
                canonicalPayload: [1, 2, 3]
            )
        )

        let prescription = try VoxeliaIsoSurfaceLayerPrescription(
            name: "Sphere Bone",
            isoValue: 100.0,
            decimationStride: 1,
            smoothIterations: 1
        )
        let mesh = try ScalarVolumeIsoSurfaceExtractor.extract(
            from: volume,
            prescription: prescription
        )
        #expect(mesh.triangleCount > 20)
        #expect(mesh.vertexCount > 20)

        let binarySTL = mesh.exportBinarySTL()
        #expect(binarySTL.count == 84 + mesh.triangleCount * 50)
        let asciiSTL = mesh.exportASCIISTL(solidName: "Sphere")
        #expect(asciiSTL.hasPrefix("solid Sphere"))
        #expect(asciiSTL.hasSuffix("endsolid Sphere"))
    }

    @Test("VoxeliaVolumeSculptor supports 3D Scissors, Crop Cube, and Undo/Redo")
    func volumeSculptorScissorsAndUndo() throws {
        let camera = try ParallelRenderCamera(
            nearPlaneOrigin: FinitePoint3D(x: -50, y: -50, z: -100),
            columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
            rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
            viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
            columnSpacing: 1.0,
            rowSpacing: 1.0,
            depth: 200.0
        )
        var sculptor = VoxeliaVolumeSculptor()
        let poly = [
            try FinitePoint2D(x: 10, y: 10),
            try FinitePoint2D(x: 40, y: 10),
            try FinitePoint2D(x: 40, y: 40),
            try FinitePoint2D(x: 10, y: 40),
        ]
        try sculptor.applyScissors(
            rasterVertices: poly,
            camera: camera,
            operation: .removeInside
        )
        #expect(sculptor.prisms.count == 1)
        #expect(sculptor.canUndo)
        #expect(try sculptor.currentClipping() != nil)

        let didUndo = sculptor.undo()
        #expect(didUndo)
        #expect(sculptor.prisms.isEmpty)
        #expect(sculptor.canRedo)
        let didRedo = sculptor.redo()
        #expect(didRedo)
        #expect(sculptor.prisms.count == 1)
    }
}
