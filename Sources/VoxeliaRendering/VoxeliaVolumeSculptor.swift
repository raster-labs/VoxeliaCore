// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial

/// Normalized 6-plane crop cube bounds (`[0.0, 1.0]` along each volume axis)
/// for interactive 3D Crop Cube manipulation.
public struct VoxeliaCropCube: Hashable, Sendable {
    public var minX: Double
    public var maxX: Double
    public var minY: Double
    public var maxY: Double
    public var minZ: Double
    public var maxZ: Double

    public static let full = VoxeliaCropCube(
        minX: 0.0, maxX: 1.0,
        minY: 0.0, maxY: 1.0,
        minZ: 0.0, maxZ: 1.0
    )

    public init(
        minX: Double = 0.0, maxX: Double = 1.0,
        minY: Double = 0.0, maxY: Double = 1.0,
        minZ: Double = 0.0, maxZ: Double = 1.0
    ) {
        self.minX = min(max(minX, 0.0), 1.0)
        self.maxX = min(max(maxX, self.minX), 1.0)
        self.minY = min(max(minY, 0.0), 1.0)
        self.maxY = min(max(maxY, self.minY), 1.0)
        self.minZ = min(max(minZ, 0.0), 1.0)
        self.maxZ = min(max(maxZ, self.minZ), 1.0)
    }

    public var isFullVolume: Bool {
        minX <= 0.0 && maxX >= 1.0 &&
        minY <= 0.0 && maxY >= 1.0 &&
        minZ <= 0.0 && maxZ >= 1.0
    }

    /// Converts the normalized crop cube into a `VoxelRegion3D` in continuous voxel index space (`-0.5 ... N - 0.5`).
    public func voxelRegion(for dimensions: VolumeDimensions) throws -> VoxelRegion3D? {
        guard !isFullVolume else { return nil }
        let xLow = -0.5 + Double(dimensions.x) * minX
        let xHigh = -0.5 + Double(dimensions.x) * maxX
        let yLow = -0.5 + Double(dimensions.y) * minY
        let yHigh = -0.5 + Double(dimensions.y) * maxY
        let zLow = -0.5 + Double(dimensions.z) * minZ
        let zHigh = -0.5 + Double(dimensions.z) * maxZ
        return try VoxelRegion3D(
            dimensions: dimensions,
            minimum: FinitePoint3D(x: xLow, y: yLow, z: zLow),
            maximum: FinitePoint3D(x: xHigh, y: yHigh, z: zHigh)
        )
    }
}

/// Interactive 3D Scissors action mode (`keepInside` vs `removeInside`).
public enum VoxeliaScissorsOperation: String, CaseIterable, Hashable, Sendable {
    /// Keeps voxels inside the extruded 2D polygon and removes outside.
    case keepInside
    /// Removes voxels inside the extruded 2D polygon and keeps outside.
    case removeInside
}

/// High-level 3D Scissors & Crop Cube state with undo/redo history over `RenderVolumeClipping`.
public struct VoxeliaVolumeSculptor: Hashable, Sendable {
    private struct Snapshot: Hashable, Sendable {
        let halfSpaces: [HalfSpace3D]
        let prisms: [PolygonalPrism3D]
        let cropCube: VoxeliaCropCube
    }

    public private(set) var cropCube: VoxeliaCropCube
    public private(set) var halfSpaces: [HalfSpace3D]
    public private(set) var prisms: [PolygonalPrism3D]
    private var undoStack: [Snapshot]
    private var redoStack: [Snapshot]

    public init(
        cropCube: VoxeliaCropCube = .full,
        halfSpaces: [HalfSpace3D] = [],
        prisms: [PolygonalPrism3D] = []
    ) {
        self.cropCube = cropCube
        self.halfSpaces = halfSpaces
        self.prisms = prisms
        self.undoStack = []
        self.redoStack = []
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public mutating func setCropCube(_ next: VoxeliaCropCube) {
        guard next != cropCube else { return }
        pushUndo()
        cropCube = next
    }

    /// Appends a 3D Scissors polygon prism extruded from `camera` through `rasterVertices`.
    public mutating func applyScissors(
        rasterVertices: [FinitePoint2D],
        camera: ParallelRenderCamera,
        operation: VoxeliaScissorsOperation,
        boundaryTolerance: Double = 0.05
    ) throws {
        let prism = try camera.polygonalPrism(
            rasterVertices: rasterVertices,
            maximumVertexCount: RenderVolumeClipping.maximumVerticesPerPrism,
            removesInside: operation == .removeInside,
            boundaryTolerance: boundaryTolerance
        )
        var nextPrisms = prisms
        if nextPrisms.count >= RenderVolumeClipping.maximumPrisms {
            nextPrisms.removeFirst()
        }
        nextPrisms.append(prism)
        _ = try RenderVolumeClipping(halfSpaces: halfSpaces, prisms: nextPrisms)
        pushUndo()
        prisms = nextPrisms
    }

    /// Appends a world-space half-space clipping plane extruded from `camera` line `(start, end)`.
    public mutating func applyClipPlane(
        from start: FinitePoint2D,
        to end: FinitePoint2D,
        camera: ParallelRenderCamera,
        keepsPositive: Bool = true,
        boundaryTolerance: Double = 0.05
    ) throws {
        let plane = try camera.halfSpace(
            through: start,
            and: end,
            keepsPositive: keepsPositive,
            boundaryTolerance: boundaryTolerance
        )
        var nextPlanes = halfSpaces
        if nextPlanes.count >= RenderVolumeClipping.maximumHalfSpaces {
            nextPlanes.removeFirst()
        }
        nextPlanes.append(plane)
        _ = try RenderVolumeClipping(halfSpaces: nextPlanes, prisms: prisms)
        pushUndo()
        halfSpaces = nextPlanes
    }

    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(Snapshot(halfSpaces: halfSpaces, prisms: prisms, cropCube: cropCube))
        halfSpaces = previous.halfSpaces
        prisms = previous.prisms
        cropCube = previous.cropCube
        return true
    }

    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(Snapshot(halfSpaces: halfSpaces, prisms: prisms, cropCube: cropCube))
        halfSpaces = next.halfSpaces
        prisms = next.prisms
        cropCube = next.cropCube
        return true
    }

    public mutating func reset() {
        guard !halfSpaces.isEmpty || !prisms.isEmpty || !cropCube.isFullVolume else { return }
        pushUndo()
        halfSpaces = []
        prisms = []
        cropCube = .full
    }

    public func currentClipping() throws -> RenderVolumeClipping? {
        guard !halfSpaces.isEmpty || !prisms.isEmpty else { return nil }
        return try RenderVolumeClipping(halfSpaces: halfSpaces, prisms: prisms)
    }

    private mutating func pushUndo() {
        undoStack.append(Snapshot(halfSpaces: halfSpaces, prisms: prisms, cropCube: cropCube))
        redoStack.removeAll()
    }
}
