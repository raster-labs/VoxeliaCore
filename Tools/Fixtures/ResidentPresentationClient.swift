// SPDX-License-Identifier: MIT
import VoxeliaMetal
import VoxeliaRendering

@MainActor
public func inspectResidentFrame(_ session: MetalRenderSession, scene: RenderScene,
  mask: MetalResidentMaskDataHandle?) async throws -> MetalResidentPresentationPreflight {
  try await session.preflightResidentPresentation(scene: scene, mode: .settled, residentMaskData: mask)
}
