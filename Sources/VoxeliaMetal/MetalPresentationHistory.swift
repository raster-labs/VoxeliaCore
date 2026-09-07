// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

import Foundation
@unsafe @preconcurrency import Metal
import VoxeliaCore
import VoxeliaRendering
import VoxeliaStorage

/// Session-owned history raster for the temporal presentation reconstruction:
/// the last presented raster of one interaction, blended by the presentation
/// fragment into the current raster and written back for the next frame.
///
/// The raster is allocated on first use at the presented viewport, accounted
/// in the session's ledger for as long as it is allocated, emptied at every
/// interaction begin, re-allocated when the viewport changes and released
/// when the session closes. A commitment with no history weight never touches
/// it.
public final class MetalPresentationHistory: @unchecked Sendable {
  public let reservationIdentity: ResourceReservationIdentity
  private let lock = NSLock()
  private var buffer: (any MTLBuffer)?
  private var viewport: RenderViewport?
  private var permit: ResourceReservationPermit?
  private var holdsPresentedFrame = false
  private var presentedCamera: ParallelRenderCamera?
  private var presentedRayRaster: RenderViewport?
  private var presentedContentIdentity: VoxeliaDigest?

  public init(reservationIdentity: ResourceReservationIdentity) {
    self.reservationIdentity = reservationIdentity
  }

  /// True while a raster is allocated and accounted.
  public var isAllocated: Bool {
    lock.withLock { buffer != nil }
  }

  /// True when the raster holds a frame presented since the last reset.
  public var holdsPresentedRaster: Bool {
    lock.withLock { holdsPresentedFrame }
  }

  /// Viewport of the allocated raster, if any.
  public var allocatedViewport: RenderViewport? {
    lock.withLock { viewport }
  }

  /// Camera of the frame the history raster currently holds, if any.
  public var presentedRasterCamera: ParallelRenderCamera? {
    lock.withLock { holdsPresentedFrame ? presentedCamera : nil }
  }

  /// Camera of the held frame when it presents the given content (a scene's
  /// `presentationContentIdentity`); a raster of other content is never
  /// blended into a frame of this one.
  public func presentedRaster(
    of contentIdentity: VoxeliaDigest
  ) -> ParallelRenderCamera? {
    lock.withLock {
      holdsPresentedFrame && presentedContentIdentity == contentIdentity
        ? presentedCamera : nil
    }
  }

  /// Camera and ray coordinates belonging to the same held frame. Keeping
  /// the ray raster distinguishes camera motion from a sampling-density
  /// change while the presented viewport stays fixed.
  func presentedRasterGeometry(
    of contentIdentity: VoxeliaDigest
  ) -> (camera: ParallelRenderCamera, rayRaster: RenderViewport?)? {
    lock.withLock {
      guard holdsPresentedFrame, presentedContentIdentity == contentIdentity,
            let presentedCamera else { return nil }
      return (presentedCamera, presentedRayRaster)
    }
  }

  /// Empties the history without releasing the raster: the next blended frame
  /// starts a new accumulation.
  public func reset() {
    lock.withLock {
      holdsPresentedFrame = false
      presentedCamera = nil
      presentedRayRaster = nil
      presentedContentIdentity = nil
    }
  }

  /// Bytes the history reserves for a viewport.
  public static func requiredBytes(for viewport: RenderViewport) throws -> UInt64 {
    let (bytes, overflow) = UInt64(viewport.pixelCount).multipliedReportingOverflow(
      by: UInt64(MemoryLayout<SIMD4<Float>>.stride)
    )
    guard !overflow else { throw MetalContractError.resourceSizeOverflow }
    return bytes
  }

  /// Returns the raster for `viewport`, allocating and reserving it when none
  /// exists or the viewport changed. A changed viewport also empties the
  /// history.
  func prepare(
    viewport: RenderViewport,
    device: any MTLDevice,
    ledger: BoundedResourceLedger
  ) async throws -> any MTLBuffer {
    if let existing = lock.withLock({ self.viewport == viewport ? buffer : nil }) {
      return existing
    }
    try await release(ledger: ledger)
    let bytes = try Self.requiredBytes(for: viewport)
    let reserved: ResourceReservationPermit
    do {
      reserved = try await ledger.reserve(reservationIdentity, requestedBytes: bytes)
    } catch StorageContractError.resourceBudgetExceeded {
      throw MetalContractError.residentVolumeBudgetExceeded
    }
    guard let allocated = device.makeBuffer(
      length: Int(bytes),
      options: .storageModePrivate
    ) else {
      try await ledger.release(reserved)
      throw MetalContractError.resourceAllocationFailed
    }
    lock.withLock {
      buffer = allocated
      permit = reserved
      self.viewport = viewport
      holdsPresentedFrame = false
      presentedCamera = nil
      presentedRayRaster = nil
      presentedContentIdentity = nil
    }
    return allocated
  }

  /// Records that the raster now holds a presented frame.
  func markPresented(
    camera: ParallelRenderCamera,
    contentIdentity: VoxeliaDigest,
    rayRaster: RenderViewport? = nil
  ) {
    lock.withLock {
      holdsPresentedFrame = true
      presentedCamera = camera
      presentedRayRaster = rayRaster
      presentedContentIdentity = contentIdentity
    }
  }

  /// Releases the raster and its reservation, if any.
  public func release(ledger: BoundedResourceLedger) async throws {
    let released: ResourceReservationPermit? = lock.withLock {
      let current = permit
      buffer = nil
      permit = nil
      viewport = nil
      holdsPresentedFrame = false
      presentedCamera = nil
      presentedRayRaster = nil
      presentedContentIdentity = nil
      return current
    }
    if let released {
      try await ledger.release(released)
    }
  }
}
