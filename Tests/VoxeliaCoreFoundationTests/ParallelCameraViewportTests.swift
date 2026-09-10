// SPDX-License-Identifier: MIT
import Testing
import VoxeliaRendering
import VoxeliaSpatial

@Suite("Parallel camera viewport reframing")
struct ParallelCameraViewportTests {
    private func fixture(reflected: Bool = false, column: Double = 2, row: Double = 2) throws -> ParallelRenderCamera {
        try ParallelRenderCamera(nearPlaneOrigin: .init(x: -6, y: -4, z: -10),
            columnDirection: .init(x: 1, y: 0, z: 0), rowDirection: .init(x: 0, y: 1, z: 0),
            viewDirection: .init(x: 0, y: 0, z: reflected ? -1 : 1),
            columnSpacing: column, rowSpacing: row, depth: 20)
    }

    @Test("changed viewing aspect retains square pixels and vertical framing without stretching")
    func squarePixels() throws {
        let source = try RenderViewport(columns: 7, rows: 5)
        let target = try RenderViewport(columns: 3, rows: 2)
        let camera = try fixture()
        let resized = try camera.resizedPreservingVerticalExtent(from: source, to: target)
        #expect(resized.columnSpacing == 5 && resized.rowSpacing == 5)
        #expect(resized.nearPlaneOrigin == (try .init(x: -5, y: -2.5, z: -10)))
        #expect(try resized.nearPlaneCenter(in: target) == .init(x: 0, y: 0, z: -10))
        #expect(try resized.farPlaneCenter(in: target) == .init(x: 0, y: 0, z: 10))
        #expect(resized.rowSpacing * 2 == 10 && resized.columnSpacing * 3 == 15)
        let fixedFootprint = try camera.resampled(from: source, to: target, preserving: .pixelSupport)
        #expect(fixedFootprint.columnSpacing != fixedFootprint.rowSpacing)
        #expect(resized.contentIdentity != fixedFootprint.contentIdentity)
    }

    @Test("anisotropic pixel aspect and reflected ray frames survive shape changes")
    func explicitAspect() throws {
        let source = try RenderViewport(columns: 7, rows: 5)
        let target = try RenderViewport(columns: 4, rows: 2)
        let camera = try fixture(reflected: true, column: 4, row: 2)
        let resized = try camera.resizedPreservingVerticalExtent(from: source, to: target)
        #expect(resized.columnSpacing == 10 && resized.rowSpacing == 5)
        #expect(resized.columnDirection == camera.columnDirection && resized.rowDirection == camera.rowDirection)
        #expect(resized.viewDirection == camera.viewDirection && resized.depth == camera.depth)
        #expect(try resized.nearPlaneCenter(in: target) == .init(x: 6, y: 0, z: -10))
        #expect(try resized.farPlaneCenter(in: target) == .init(x: 6, y: 0, z: -30))
    }

    @Test("odd even singleton and oblique viewports retain pixel aspect and central ray")
    func viewportSequence() throws {
        let source = try RenderViewport(columns: 7, rows: 5)
        let camera = try fixture().orbited(azimuthRadians: 0.37, elevationRadians: -0.19, in: source)
        let centre = try camera.nearPlaneCenter(in: source)
        for (columns, rows) in [(1, 1), (1, 8), (6, 1), (11, 9)] {
            let target = try RenderViewport(columns: columns, rows: rows)
            let resized = try camera.resizedPreservingVerticalExtent(from: source, to: target)
            #expect(resized.columnSpacing == resized.rowSpacing)
            #expect(abs(resized.rowSpacing * Double(rows) - 10) < 1e-12)
            #expect(try centre.displacement(to: resized.nearPlaneCenter(in: target)).magnitude() < 1e-12)
            let replay = try resized.resizedPreservingVerticalExtent(from: target, to: source)
            #expect(try replay.nearPlaneOrigin.displacement(to: camera.nearPlaneOrigin).magnitude() < 1e-12)
            #expect(abs(replay.columnSpacing - 2) < 1e-12 && abs(replay.rowSpacing - 2) < 1e-12)
        }
    }

    @Test("unchanged viewport preserves the exact camera identity")
    func unchanged() throws {
        let source = try RenderViewport(columns: 7, rows: 5)
        let camera = try fixture()
        #expect(try camera.resizedPreservingVerticalExtent(from: source, to: source) == camera)
    }

    @Test("unrepresentable height horizontal scale and spacing underflow refuse")
    func refusals() throws {
        let source = try RenderViewport(columns: 1, rows: 5)
        let target = try RenderViewport(columns: 1, rows: 1)
        for camera in [try fixture(column: 2, row: .greatestFiniteMagnitude),
                       try fixture(column: .greatestFiniteMagnitude, row: 2)] {
            #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
                try camera.resizedPreservingVerticalExtent(from: source, to: target)
            }
        }
        let camera = try fixture(column: .leastNonzeroMagnitude, row: .leastNonzeroMagnitude)
        #expect(throws: RenderingContractError.cameraArithmeticOverflow) {
            try camera.resizedPreservingVerticalExtent(from: target, to: source)
        }
    }
}
