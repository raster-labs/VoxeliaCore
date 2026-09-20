// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore tests support Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaCore tests require Apple Silicon ARM64.")
#endif

import Testing
@testable import VoxeliaImaging
import VoxeliaSpatial

struct PlanarVoxelBrushStrokeTests {
    @Test("conservative candidates match a full scan for oblique anisotropic translated grids")
    func pruningEquivalence() throws {
        let unit = 0.5.squareRoot()
        for offset in [0.0, 1_000_000_000_000] {
            let geometry = try VoxelCenterGeometry(dimensions: .init(x: 9, y: 7, z: 5),
                origin: .init(x: offset, y: -offset, z: offset), xDirection: .init(x: 0, y: 1, z: 0),
                yDirection: .init(x: -1, y: 0, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
                spacing: .init(x: 0.5, y: 2, z: 1.5))
            let oblique = try CartesianFrame3D(origin: geometry.frame.origin,
                xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: unit, z: unit),
                zAxis: .init(x: 0, y: -unit, z: unit))
            for frame in [geometry.frame, oblique] {
                for radius in [0.01, 0.5, 2.0.nextDown, 2.0.nextUp] {
                    for depth in [0.0, 0.75, 3.0] {
                        let stroke = try PlanarVoxelBrushStroke(frame: frame,
                            points: [.init(x: -1, y: 0), .init(x: 3, y: 4), .init(x: 2, y: -1)],
                            radius: radius, halfDepth: depth, maximumPointCount: 3)
                        var expected: [VoxelMembershipEdit] = []
                        for slice in 0..<5 {
                            for row in 0..<7 {
                                for column in 0..<9 where try stroke.contains(
                                    geometry.worldCenter(x: column, y: row, z: slice)) {
                                    expected.append(.init(voxel: .init(x: column, y: row, z: slice), included: true))
                                }
                            }
                        }
                        #expect(try stroke.assignments(in: geometry, included: true,
                            maximumTests: 630, maximumEdits: 315) == expected)
                    }
                }
            }
        }
    }

    @Test("a small stroke prunes distant grid regions rather than testing every voxel")
    func sparseCandidates() throws {
        let geometry = try VoxelCenterGeometry(dimensions: .init(x: 64, y: 64, z: 64),
            origin: .init(x: 0, y: 0, z: 0), xDirection: .init(x: 1, y: 0, z: 0),
            yDirection: .init(x: 0, y: 1, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
            spacing: .init(x: 1, y: 1, z: 1))
        let stroke = try PlanarVoxelBrushStroke(frame: geometry.frame, points: [.zero],
            radius: 0.1, halfDepth: 0, maximumPointCount: 1)
        var visited = 0
        try PlanarVoxelBrushCandidates(geometry: geometry, stroke: stroke).visit { _, _, _ in visited += 1 }
        #expect(visited == 1)
        #expect(try stroke.assignments(in: geometry, included: true, maximumTests: 262_144,
            maximumEdits: 1).map(\.voxel) == [.init(x: 0, y: 0, z: 0)])
    }

    @Test("continuous capsules include endpoints and closed depth boundaries without duplicate voxels")
    func raster() throws {
        let geometry = try geometry()
        let stroke = try PlanarVoxelBrushStroke(frame: geometry.frame,
            points: [.init(x: 0, y: 0), .init(x: 4, y: 0), .init(x: 4, y: 0)],
            radius: 1, halfDepth: 0, maximumPointCount: 3)
        let edits = try stroke.assignments(in: geometry, included: false, maximumTests: 30, maximumEdits: 10)
        #expect(edits.count == 10 && Set(edits.map(\.voxel)).count == 10)
        #expect(edits.allSatisfy { !$0.included && $0.voxel.y <= 1 && $0.voxel.z == 0 })
        #expect(edits.map { $0.voxel.x } == [0, 1, 2, 3, 4, 0, 1, 2, 3, 4])
        #expect(try stroke.contains(.init(x: 2, y: 1, z: 0)))
        #expect(try !stroke.contains(.init(x: 2, y: 1.0001, z: 0)))
        #expect(try !stroke.contains(.init(x: 2, y: 0, z: 0.0001)))
    }

    @Test("world radius respects anisotropic spacing and rotated frames")
    func rotated() throws {
        let geometry = try VoxelCenterGeometry(dimensions: .init(x: 3, y: 3, z: 2),
            origin: .init(x: 10, y: 20, z: 30), xDirection: .init(x: 0, y: 1, z: 0),
            yDirection: .init(x: -1, y: 0, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
            spacing: .init(x: 2, y: 3, z: 4))
        let stroke = try PlanarVoxelBrushStroke(frame: geometry.frame, points: [.zero],
            radius: 3, halfDepth: 4, maximumPointCount: 1)
        let result = try stroke.assignments(in: geometry, included: true, maximumTests: 18, maximumEdits: 6)
        let expected: [VoxelSelectionSeed] = [.init(x: 0, y: 0, z: 0), .init(x: 1, y: 0, z: 0),
            .init(x: 0, y: 1, z: 0), .init(x: 0, y: 0, z: 1), .init(x: 1, y: 0, z: 1),
            .init(x: 0, y: 1, z: 1)]
        #expect(result.map(\.voxel) == expected)
    }

    @Test("invalid parameters and exact work/output limits refuse")
    func limits() throws {
        let geometry = try geometry()
        let stroke = try PlanarVoxelBrushStroke(frame: geometry.frame, points: [.zero],
            radius: 1, halfDepth: 0, maximumPointCount: 1)
        #expect(throws: PlanarVoxelBrushError.workLimitExceeded) {
            try stroke.assignments(in: geometry, included: true, maximumTests: 14, maximumEdits: 15)
        }
        #expect(throws: PlanarVoxelBrushError.outputLimitExceeded) {
            try stroke.assignments(in: geometry, included: true, maximumTests: 15, maximumEdits: 2)
        }
        #expect(throws: PlanarVoxelBrushError.invalidParameters) {
            try PlanarVoxelBrushStroke(frame: geometry.frame, points: [], radius: 1,
                halfDepth: 0, maximumPointCount: 1)
        }
        for radius in [0, -1, .infinity, .nan] {
            #expect(throws: PlanarVoxelBrushError.invalidParameters) {
                try PlanarVoxelBrushStroke(frame: geometry.frame, points: [.zero], radius: radius,
                    halfDepth: 0, maximumPointCount: 1)
            }
        }
    }

    @Test("oblique frames preserve physical radius and depth; extreme arithmetic refuses")
    func oblique() throws {
        let unit = 0.5.squareRoot()
        let frame = try CartesianFrame3D(origin: .init(x: 0, y: 0, z: 0),
            xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: unit, z: unit),
            zAxis: .init(x: 0, y: -unit, z: unit))
        let stroke = try PlanarVoxelBrushStroke(frame: frame,
            points: [.zero, .init(x: 2, y: 0)], radius: 0.5, halfDepth: 0, maximumPointCount: 2)
        #expect(try stroke.contains(.init(x: 1, y: 0.25, z: 0.25)))
        #expect(try !stroke.contains(.init(x: 1, y: 0.5, z: 0.5)))
        #expect(try !stroke.contains(.init(x: 1, y: 0.25, z: -0.25)))
        let extreme = try PlanarVoxelBrushStroke(frame: frame,
            points: [.init(x: -.greatestFiniteMagnitude, y: 0), .init(x: .greatestFiniteMagnitude, y: 0)],
            radius: 1, halfDepth: 0, maximumPointCount: 2)
        #expect(throws: PlanarVoxelBrushError.arithmeticOverflow) {
            try extreme.contains(.init(x: 0, y: 0, z: 0))
        }
    }

    @Test("cancelled rasterization cannot return partial assignments")
    func cancellation() async throws {
        let geometry = try geometry()
        let stroke = try PlanarVoxelBrushStroke(frame: geometry.frame, points: [.zero],
            radius: 1, halfDepth: 0, maximumPointCount: 1)
        let pending = Task {
            while !Task.isCancelled { await Task.yield() }
            return try stroke.assignments(in: geometry, included: true, maximumTests: 15, maximumEdits: 15)
        }
        pending.cancel()
        await #expect(throws: CancellationError.self) { try await pending.value }
    }

    private func geometry() throws -> VoxelCenterGeometry {
        try .init(dimensions: .init(x: 5, y: 3, z: 1), origin: .init(x: 0, y: 0, z: 0),
            xDirection: .init(x: 1, y: 0, z: 0), yDirection: .init(x: 0, y: 1, z: 0),
            zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: 1, y: 1, z: 1))
    }
}
