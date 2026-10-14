// SPDX-License-Identifier: MIT

import CoreGraphics
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaRendering
#if os(macOS)
  @unsafe @preconcurrency import AppKit
#endif

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

final class MetalPresentationDrawableLease: @unchecked Sendable {
  let semantic: RenderPresentationTargetLeaseDescriptor
  let drawable: any CAMetalDrawable
  let drawableID: UInt64
  let permitsScheduledFallback: Bool

  init(
    semantic: RenderPresentationTargetLeaseDescriptor,
    drawable: any CAMetalDrawable,
    drawableID: UInt64,
    permitsScheduledFallback: Bool
  ) {
    self.semantic = semantic
    self.drawable = drawable
    self.drawableID = drawableID
    self.permitsScheduledFallback = permitsScheduledFallback
  }
}

/// Main-actor owner of one CAMetalLayer. It exposes no drawable publicly; the
/// Core Metal executor acquires one exact single-use lease after semantic
/// presentation admission and returns it only after the presented callback.
@MainActor
public final class MetalLayerPresentationTarget {
  public private(set) var descriptor: RenderPresentationTargetDescriptor
  public let deviceRegistryID: UInt64

  private let layer: CAMetalLayer
  private var isActive = true
  private var outstandingDrawableID: UInt64?
  #if targetEnvironment(simulator)
    private var simulatorDrawableIdentity: UInt64 = 0
  #endif

  public convenience init(
    layer: CAMetalLayer,
    surfaceIdentity: RenderPresentationSurfaceIdentity,
    viewport: RenderViewport
  ) throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      throw MetalContractError.deviceUnavailable
    }
    try self.init(
      layer: layer,
      surfaceIdentity: surfaceIdentity,
      viewport: viewport,
      device: device
    )
  }

  public init(
    layer: CAMetalLayer,
    surfaceIdentity: RenderPresentationSurfaceIdentity,
    viewport: RenderViewport,
    device: any MTLDevice
  ) throws {
    descriptor = try RenderPresentationTargetDescriptor(
      surfaceIdentity: surfaceIdentity,
      viewport: viewport,
      outputProfile: .displayPremultipliedRGBA8
    )
    self.layer = layer
    deviceRegistryID = device.registryID
    layer.device = device
    layer.pixelFormat = .bgra8Unorm_srgb
    layer.framebufferOnly = true
    layer.drawableSize = CGSize(width: viewport.columns, height: viewport.rows)
    layer.isOpaque = true
  }

  public func resize(to viewport: RenderViewport) throws {
    guard outstandingDrawableID == nil else {
      throw MetalContractError.presentationTargetBusy
    }
    descriptor = try RenderPresentationTargetDescriptor(
      surfaceIdentity: descriptor.surfaceIdentity,
      viewport: viewport,
      outputProfile: .displayPremultipliedRGBA8
    )
    layer.drawableSize = CGSize(width: viewport.columns, height: viewport.rows)
  }

  public func setActive(_ active: Bool) {
    isActive = active
  }

  public func invalidate() {
    isActive = false
  }

  func acquire(
    semantic: RenderPresentationTargetLeaseDescriptor,
    expectedDeviceRegistryID: UInt64
  ) throws -> MetalPresentationDrawableLease {
    guard isActive else {
      throw MetalContractError.presentationTargetInactive
    }
    guard outstandingDrawableID == nil else {
      throw MetalContractError.presentationTargetBusy
    }
    guard semantic.target == descriptor else {
      throw MetalContractError.presentationTargetDescriptorMismatch
    }
    guard
      expectedDeviceRegistryID == deviceRegistryID,
      layer.device?.registryID == deviceRegistryID
    else {
      throw MetalContractError.presentationDeviceMismatch
    }
    guard let drawable = layer.nextDrawable() else {
      throw MetalContractError.drawableUnavailable
    }
    #if targetEnvironment(simulator)
      // The simulator SDK omits MTLDrawable.drawableID (TARGET_OS_SIMULATOR
      // exclusion in Metal). Lease identity only requires uniqueness per
      // outstanding drawable on this target, which the one-outstanding lease
      // already serializes; a monotonic counter supplies it.
      simulatorDrawableIdentity &+= 1
      let drawableID = simulatorDrawableIdentity
    #else
      guard let drawableID = UInt64(exactly: drawable.drawableID) else {
        throw MetalContractError.drawableIdentifierOverflow
      }
    #endif
    let texture = drawable.texture
    guard
      texture.device.registryID == deviceRegistryID,
      texture.width == descriptor.viewport.columns,
      texture.height == descriptor.viewport.rows,
      texture.depth == 1,
      texture.mipmapLevelCount == 1,
      texture.sampleCount == 1,
      texture.textureType == .type2D,
      texture.pixelFormat == .bgra8Unorm_srgb,
      texture.usage.contains(.renderTarget)
    else {
      throw MetalContractError.drawableTextureMismatch
    }
    outstandingDrawableID = drawableID
    return MetalPresentationDrawableLease(
      semantic: semantic,
      drawable: drawable,
      drawableID: drawableID,
      permitsScheduledFallback: isVisiblyHosted
    )
  }

  private var isVisiblyHosted: Bool {
    #if os(macOS)
      var candidate: CALayer? = layer
      while let current = candidate {
        if let view = current.delegate as? NSView,
          !view.isHidden,
          let window = unsafe view.window,
          window.occlusionState.contains(.visible)
        {
          return true
        }
        candidate = current.superlayer
      }
      return false
    #else
      return true
    #endif
  }

  func finish(drawableID: UInt64) throws {
    guard outstandingDrawableID == drawableID else {
      throw MetalContractError.drawableLeaseMismatch
    }
    outstandingDrawableID = nil
  }
}
