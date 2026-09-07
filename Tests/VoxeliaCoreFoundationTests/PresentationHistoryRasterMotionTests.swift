// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaCore
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Presentation history motion across ray rasters")
struct PresentationHistoryRasterMotionTests {
  @Test("density changes at the same pose preserve retained history in both directions")
  func densityChangeIsNotMotion() throws {
    let full = try RenderViewport(columns: 2_604, rows: 1_672)
    let preview = try RenderViewport(columns: 960, rows: 616)
    for (previousRaster, currentRaster) in [(full, preview), (preview, full)] {
      let previous = try Self.camera(raster: previousRaster)
      let current = try Self.camera(raster: currentRaster)
      let request = try Self.request(camera: current, raster: currentRaster)
      let history = try Self.history()
      history.markPresented(
        camera: previous,
        contentIdentity: request.scene.presentationContentIdentity,
        rayRaster: previousRaster
      )
      let displacement = try MetalVolumeExecutor.presentationMotionDisplacement(
        from: previous, to: current, geometry: request.scene.volume.geometry,
        previousRaster: previousRaster, currentRaster: currentRaster
      )
      #expect(abs(displacement) <= 1e-10)
      let row = try MetalVolumeExecutor.presentationPolicyRow(
        .zero, request: request, history: history, directive: .blend
      )
      #expect(abs(row.z - 0.7) <= 1e-6)
      #expect(row.w == 1)
    }
  }

  @Test("translation is measured in the current raster after a density transition")
  func translatedDensityChange() throws {
    let full = try RenderViewport(columns: 2_604, rows: 1_672)
    let preview = try RenderViewport(columns: 960, rows: 616)
    let previous = try Self.camera(raster: full)
    let current = try Self.camera(raster: preview, offsetX: 0.025, offsetY: -0.05)
    let request = try Self.request(camera: current, raster: preview)
    let expected = hypot(0.025 / current.columnSpacing, 0.05 / current.rowSpacing)
    let displacement = try MetalVolumeExecutor.presentationMotionDisplacement(
      from: previous, to: current, geometry: request.scene.volume.geometry,
      previousRaster: full, currentRaster: preview
    )
    #expect(abs(displacement - expected) <= 1e-10)
  }

  @Test("small zoom and orbit preserve actual motion while ignoring the raster transition")
  func zoomAndOrbitMotion() throws {
    let full = try RenderViewport(columns: 2_604, rows: 1_672)
    let preview = try RenderViewport(columns: 960, rows: 616)
    for (zoom, yaw) in [(1.02, 0.0), (1.0, 0.01)] {
      let previous = try Self.camera(raster: full)
      let current = try Self.camera(raster: preview, zoom: zoom, yaw: yaw)
      let request = try Self.request(camera: current, raster: preview)
      let expected = Self.expectedMotion(current: current, zoom: zoom, yaw: yaw)
      let history = try Self.history()
      history.markPresented(
        camera: previous,
        contentIdentity: request.scene.presentationContentIdentity,
        rayRaster: full
      )
      let displacement = try MetalVolumeExecutor.presentationMotionDisplacement(
        from: previous, to: current, geometry: request.scene.volume.geometry,
        previousRaster: full, currentRaster: preview
      )
      #expect(displacement > 0)
      #expect(displacement < 48)
      #expect(abs(displacement - expected) <= 1e-10)
      let row = try MetalVolumeExecutor.presentationPolicyRow(
        .zero, request: request, history: history, directive: .blend
      )
      #expect(abs(Double(row.z) - 0.7 * (1 - expected / 48)) <= 1e-6)
      #expect(row.w == 1)
    }
  }

  @Test("raster metadata remains content-bound and is cleared on reset")
  func contentAndResetAuthority() throws {
    let raster = try RenderViewport(columns: 960, rows: 616)
    let camera = try Self.camera(raster: raster)
    let request = try Self.request(camera: camera, raster: raster)
    let history = try Self.history()
    history.markPresented(
      camera: camera, contentIdentity: request.scene.presentationContentIdentity,
      rayRaster: raster
    )
    let held = try #require(
      history.presentedRasterGeometry(of: request.scene.presentationContentIdentity)
    )
    #expect(held.camera == camera)
    #expect(held.rayRaster == raster)
    #expect(history.presentedRasterGeometry(of: request.scene.volume.contentIdentity) == nil)
    let replaced = try MetalVolumeExecutor.presentationPolicyRow(
      .zero, request: request, history: history, directive: .replace
    )
    #expect(replaced.z == 0)
    #expect(replaced.w == 0)
    history.reset()
    #expect(history.presentedRasterGeometry(of: request.scene.presentationContentIdentity) == nil)
    let reset = try MetalVolumeExecutor.presentationPolicyRow(
      .zero, request: request, history: history, directive: .blend
    )
    #expect(reset.w == 0)
  }

  /// Independently projected corner offsets around the fixed (4, 3, 2)
  /// centre. Express both views in the new raster before taking distances.
  private static func expectedMotion(
    current: ParallelRenderCamera, zoom: Double, yaw: Double
  ) -> Double {
    var total = 0.0
    for x in [-4.0, 4.0] {
      for y in [-3.0, 3.0] {
        for z in [-2.0, 2.0] {
          let dx = ((cos(yaw) - 1 / zoom) * x - sin(yaw) * z)
            / current.columnSpacing
          let dy = y * (1 - 1 / zoom) / current.rowSpacing
          total += hypot(dx, dy)
        }
      }
    }
    return total / 8
  }

  private static func camera(
    raster: RenderViewport, zoom: Double = 1, yaw: Double = 0,
    offsetX: Double = 0, offsetY: Double = 0
  ) throws -> ParallelRenderCamera {
    let width = 12 / zoom
    let height = 10 / zoom
    return try ParallelRenderCamera(
      nearPlaneOrigin: FinitePoint3D(
        x: 4 - 8 * sin(yaw) - width * 0.5 * cos(yaw) + offsetX,
        y: 3 - height * 0.5 + offsetY,
        z: 2 - 8 * cos(yaw) + width * 0.5 * sin(yaw)
      ),
      columnDirection: UnitVector3D(x: cos(yaw), y: 0, z: -sin(yaw)),
      rowDirection: UnitVector3D(x: 0, y: 1, z: 0),
      viewDirection: UnitVector3D(x: sin(yaw), y: 0, z: cos(yaw)),
      columnSpacing: width / Double(raster.columns - 1),
      rowSpacing: height / Double(raster.rows - 1),
      depth: 16
    )
  }

  private static func request(
    camera: ParallelRenderCamera, raster: RenderViewport
  ) throws -> RenderRequest {
    let volume = try PH03Fixture.volume(
      dimensions: (9, 7, 5), values: [UInt8](repeating: 64, count: 9 * 7 * 5)
    )
    let scene = try RenderScene(
      volume: volume, camera: camera,
      transferFunction: RenderTransferFunction(controlPoints: [
        RenderTransferControlPoint(
          scalar: 0, value: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
        ),
        RenderTransferControlPoint(
          scalar: 255, value: RenderLinearRGBA(red: 1, green: 1, blue: 1, opacity: 1)
        ),
      ]),
      background: RenderLinearRGBA(red: 0, green: 0, blue: 0, opacity: 0)
    )
    let quality = try RenderQualityCommitment(
      sampleStepLength: 1, referenceSampleLength: 1,
      maximumPixelCount: UInt64(raster.pixelCount), maximumSamplesPerRay: 16,
      maximumTotalSamples: UInt64(raster.pixelCount) * 16,
      presentationReconstructionRadius: 0, presentationHistoryWeight: 0.7,
      presentationRayRaster: raster, presentationHistoryMotionScale: 48,
      retainsPresentationHistory: true
    )
    return try RenderRequest(
      scene: scene, viewport: RenderViewport(columns: 2_604, rows: 1_672),
      quality: quality, outputProfile: .displayPremultipliedRGBA8,
      outputIntent: .presentationOnly
    )
  }

  private static func history() throws -> MetalPresentationHistory {
    MetalPresentationHistory(
      reservationIdentity: try ResourceReservationIdentity(
        opaqueIdentity: VoxeliaOpaqueIdentity(
          domain: VoxeliaDigestDomain("voxelia.tests.history-raster-motion.v1"),
          canonicalPayload: [1]
        )
      )
    )
  }
}
