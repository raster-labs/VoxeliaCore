// SPDX-License-Identifier: MIT

import CoreGraphics
@unsafe @preconcurrency import Metal
@unsafe @preconcurrency import QuartzCore
import VoxeliaRendering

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
  let minimumPresentationDuration: RenderPolicyDuration?
  let initialPresentationOpportunity: (@MainActor @Sendable () async throws -> Void)?

  init(
    semantic: RenderPresentationTargetLeaseDescriptor,
    drawable: any CAMetalDrawable,
    drawableID: UInt64,
    initialPresentationOpportunity: (@MainActor @Sendable () async throws -> Void)? = nil,
    minimumPresentationDuration: RenderPolicyDuration? = nil
  ) {
    self.semantic = semantic
    self.drawable = drawable
    self.drawableID = drawableID
    self.minimumPresentationDuration = minimumPresentationDuration
    self.initialPresentationOpportunity = initialPresentationOpportunity
  }
}

/// Main-actor owner of one CAMetalLayer. It exposes no drawable publicly; the
/// Core Metal executor acquires one exact single-use lease after semantic
/// presentation admission. The requested evidence determines when execution
/// completes; the target makes no inference from host UI visibility.
@MainActor
public final class MetalLayerPresentationTarget {
  public private(set) var descriptor: RenderPresentationTargetDescriptor
  public let deviceRegistryID: UInt64
  /// Defaults to the historical single-frame lane. Two permits overlapping
  /// actual-positive scalar plane/raster waits; callers must drain all operations
  /// before resizing. Volume presentation retains its capacity-one contract.
  public let maximumInFlightPresentations: Int
  /// Required for capacity two and supplied from the attached host's validated
  /// display cadence. It schedules minimum display duration, never supplies
  /// actual presentation evidence. Capacity one preserves its prior scheduling.
  public let minimumPresentationDuration: RenderPolicyDuration?

  private let layer: CAMetalLayer
  private let initialPresentationOpportunity: (@MainActor @Sendable () async throws -> Void)?
  private var isActive = true
  private var outstandingDrawableIDs: Set<UInt64> = []
  #if targetEnvironment(simulator)
    private var simulatorDrawableIdentity: UInt64 = 0
  #endif

  /// The optional host clock signals that an initial frame had an opportunity
  /// to display. It may shorten only the first retry wait, never supply evidence.
  /// The callback must be bounded and cooperate with cancellation; its lifetime
  /// is joined before the frame finishes. Omitting it preserves the prior wait.
  public convenience init(
    layer: CAMetalLayer,
    surfaceIdentity: RenderPresentationSurfaceIdentity,
    viewport: RenderViewport,
    initialPresentationOpportunity: (@MainActor @Sendable () async throws -> Void)? = nil,
    maximumInFlightPresentations: Int = 1,
    minimumPresentationDuration: RenderPolicyDuration? = nil
  ) throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
      throw MetalContractError.deviceUnavailable
    }
    try self.init(
      layer: layer,
      surfaceIdentity: surfaceIdentity,
      viewport: viewport,
      device: device,
      initialPresentationOpportunity: initialPresentationOpportunity,
      maximumInFlightPresentations: maximumInFlightPresentations,
      minimumPresentationDuration: minimumPresentationDuration
    )
  }

  public init(
    layer: CAMetalLayer,
    surfaceIdentity: RenderPresentationSurfaceIdentity,
    viewport: RenderViewport,
    device: any MTLDevice,
    initialPresentationOpportunity: (@MainActor @Sendable () async throws -> Void)? = nil,
    maximumInFlightPresentations: Int = 1,
    minimumPresentationDuration: RenderPolicyDuration? = nil
  ) throws {
    guard (1...2).contains(maximumInFlightPresentations) else {
      throw RenderingContractError.invalidPresentationCapacity
    }
    #if targetEnvironment(simulator)
      // The simulator SDK provides neither paced presentation nor actual evidence.
      // Preserve its explicit scheduled capacity-one contract.
      guard maximumInFlightPresentations == 1 else {
        throw RenderingContractError.invalidPresentationCapacity
      }
    #endif
    guard maximumInFlightPresentations == 1 || minimumPresentationDuration != nil else {
      throw RenderingContractError.invalidPresentationCapacity
    }
    self.minimumPresentationDuration = maximumInFlightPresentations == 2 ? minimumPresentationDuration : nil
    self.maximumInFlightPresentations = maximumInFlightPresentations
    descriptor = try RenderPresentationTargetDescriptor(
      surfaceIdentity: surfaceIdentity,
      viewport: viewport,
      outputProfile: .displayPremultipliedRGBA8
    )
    self.layer = layer
    self.initialPresentationOpportunity = initialPresentationOpportunity
    deviceRegistryID = device.registryID
    layer.device = device
    layer.pixelFormat = .bgra8Unorm_srgb
    layer.framebufferOnly = true
    layer.drawableSize = CGSize(width: viewport.columns, height: viewport.rows)
    layer.isOpaque = true
  }

  public func resize(to viewport: RenderViewport) throws {
    guard outstandingDrawableIDs.isEmpty else {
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
    guard outstandingDrawableIDs.count < maximumInFlightPresentations else {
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
      // outstanding drawable on this target, including the opt-in two-lease lane; a monotonic counter supplies it.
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
    guard outstandingDrawableIDs.insert(drawableID).inserted else {
      throw MetalContractError.drawableLeaseMismatch
    }
    return MetalPresentationDrawableLease(
      semantic: semantic,
      drawable: drawable,
      drawableID: drawableID,
      initialPresentationOpportunity: initialPresentationOpportunity,
      minimumPresentationDuration: minimumPresentationDuration
    )
  }

  package var outstandingPresentationCount: Int { outstandingDrawableIDs.count }

  func finish(drawableID: UInt64) throws {
    guard outstandingDrawableIDs.remove(drawableID) != nil else {
      throw MetalContractError.drawableLeaseMismatch
    }
  }
}
