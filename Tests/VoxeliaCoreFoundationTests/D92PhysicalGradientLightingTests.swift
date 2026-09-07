// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaGeometry
import VoxeliaRendering
import VoxeliaSpatial

@Suite("D92 physical-gradient volume lighting")
struct D92PhysicalGradientLightingTests {
    @Test("lighting is explicit and changes scene identity")
    func explicitSceneIdentity() throws {
        let baseline = try RenderScene(
            volume: PH03Fixture.volume(
                dimensions: (2, 2, 2),
                values: [0, 1, 2, 3, 4, 5, 6, 7]
            ),
            camera: ParallelRenderCamera(
                nearPlaneOrigin: FinitePoint3D(x: 0, y: 0, z: 0),
                columnDirection: UnitVector3D(x: 1, y: 0, z: 0),
                rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
                viewDirection: UnitVector3D(x: 0, y: 0, z: 1),
                columnSpacing: 1,
                rowSpacing: 1,
                depth: 2
            ),
            transferFunction: RenderTransferFunction(controlPoints: [
                RenderTransferControlPoint(
                    scalar: 0,
                    value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
                ),
                RenderTransferControlPoint(
                    scalar: 7,
                    value: RenderLinearRGBA(red: 1, green: 1, blue: 1, opacity: 1)
                ),
            ]),
            background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
        )
        let lit = try RenderScene(
            volume: baseline.volume,
            camera: baseline.camera,
            transferFunction: baseline.transferFunction,
            background: baseline.background,
            lighting: .physicalGradientHeadlight
        )
        #expect(baseline.lighting == .none)
        #expect(lit.lighting == .physicalGradientHeadlight)
        #expect(lit.contentIdentity != baseline.contentIdentity)
    }

    @Test("shader uses physically spaced central differences and a bounded headlight")
    func governedShaderContract() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Shaders/VoxeliaVolume.metal")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)
        #expect(source.contains("physicalGradient"))
        // Physically spaced central differences over the policy stencil radius
        // (radius one is the historical D92 stencil).
        #expect(source.contains("const float baseline = 2.0f * stencilRadius;"))
        #expect(source.contains("baseline * spacing.x"))
        #expect(source.contains("baseline * spacing.y"))
        #expect(source.contains("baseline * spacing.z"))
        #expect(source.contains("physicalGradientHeadlight && classified.w > 0.001f"))
        #expect(source.contains("float3(1.0f)"))
    }
}
