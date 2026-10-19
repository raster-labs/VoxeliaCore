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
import VoxeliaImaging
import VoxeliaStorage

/// Block layout of the scalar ranges of one resident volume: one
/// `(minimum, maximum)` pair per cube of `MetalResidentBlockRanges.blockEdge`
/// voxels per axis, x fastest (`(z * blockCountY + y) * blockCountX + x`).
public struct MetalResidentBlockRangeLayout: Hashable, Sendable {
  public let blockCountX: Int
  public let blockCountY: Int
  public let blockCountZ: Int
  public let blockCount: Int
  public let byteCount: Int
}

/// Session-owned scalar ranges of the resident volume's blocks, the
/// Core-internal witness behind exact empty-space skipping: the resident
/// march steps over every sample whose block, with a one-voxel halo, cannot
/// classify to any opacity or holds no included voxel.
///
/// The ranges are computed once per resident volume from the resident
/// samples, allocated in their own buffer, accounted in the session's ledger
/// for as long as they are allocated and released when the session closes or
/// the resident volume is evicted or replaced. They are neither part of the
/// resident volume footprint nor of the preflight: the presentation-history
/// precedent. A range set is bound only to the volume it was computed from;
/// any other volume identity recomputes.
public final class MetalResidentBlockRanges: @unchecked Sendable {
  /// Voxels per block axis.
  public static let blockEdge = 8

  /// The range written for a block whose haloed footprint holds no included
  /// voxel: the minimum exceeds the maximum, so no scalar lies inside it.
  public static let excludedRange = SIMD2<Float>(
    Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude
  )

  /// Relative widening of every included range so that the float trilinear
  /// reconstruction of the kernel, whose rounding can place a value a few
  /// units in the last place outside the exact convex hull of its corners,
  /// never classifies a skipped sample to a positive opacity. The kernel's
  /// worst-case excess is below one part in 2^18; the guard is one part in
  /// 2^16 of the block's largest magnitude.
  public static let rangeGuard = Float(1.0 / 65_536.0)

  public let reservationIdentity: ResourceReservationIdentity
  private let lock = NSLock()
  private var buffer: (any MTLBuffer)?
  private var layout: MetalResidentBlockRangeLayout?
  private var volumeIdentity: VoxeliaDigest?
  private var permit: ResourceReservationPermit?
  private var activeUseCount = 0

  public init(reservationIdentity: ResourceReservationIdentity) {
    self.reservationIdentity = reservationIdentity
  }

  /// True while a range set is allocated and accounted.
  public var isAllocated: Bool {
    lock.withLock { buffer != nil }
  }

  /// Identity of the volume the allocated ranges were computed from, if any.
  public var preparedVolumeIdentity: VoxeliaDigest? {
    lock.withLock { volumeIdentity }
  }

  /// Layout of the allocated ranges, if any.
  public var preparedLayout: MetalResidentBlockRangeLayout? {
    lock.withLock { layout }
  }

  /// Bytes the ledger accounts for the allocated ranges; zero when none.
  public var accountedBytes: UInt64 {
    lock.withLock { permit?.footprint.accountedBytes ?? 0 }
  }

  /// Covers preparation and GPU completion, including actor suspension.
  /// Budget recovery may discard the optional cache only for its sole user.
  func beginUse() throws {
    try lock.withLock {
      guard activeUseCount < Int.max else { throw MetalContractError.resourceSizeOverflow }
      activeUseCount += 1
    }
  }

  func endUse() {
    lock.withLock { activeUseCount -= 1 }
  }

  /// Concurrent users may share a completed cache, but must not race the
  /// same reservation while a first preparation is suspended at the ledger.
  func canPrepareForCurrentUse(volumeIdentity: VoxeliaDigest) -> Bool {
    lock.withLock {
      activeUseCount <= 1 || (buffer != nil && self.volumeIdentity == volumeIdentity)
    }
  }

  /// Drops an optional cache only when no other operation can still bind it
  /// or hold it for GPU execution. The caller has not yet bound this frame.
  func releaseIfSoleUser(ledger: BoundedResourceLedger) async throws -> Bool {
    let released: ResourceReservationPermit? = lock.withLock {
      guard activeUseCount == 1, let current = permit else { return nil }
      buffer = nil
      permit = nil
      layout = nil
      volumeIdentity = nil
      return current
    }
    guard let released else { return false }
    try await ledger.release(released)
    return true
  }

  /// Block layout for a volume of `dimensions`. Refuses (`VOX-MTL-040`) any
  /// count that overflows or a block coordinate the kernel cannot address.
  public static func layout(
    dimensions: VolumeDimensions
  ) throws -> MetalResidentBlockRangeLayout {
    let counts = try [dimensions.x, dimensions.y, dimensions.z].map { extent -> Int in
      guard extent > 0 else { throw MetalContractError.residentBlockRangeLayoutOverflow }
      let (adjusted, overflow) = extent.addingReportingOverflow(blockEdge - 1)
      guard !overflow else { throw MetalContractError.residentBlockRangeLayoutOverflow }
      let count = adjusted / blockEdge
      guard UInt32(exactly: count) != nil else {
        throw MetalContractError.residentBlockRangeLayoutOverflow
      }
      return count
    }
    let (plane, planeOverflow) = counts[0].multipliedReportingOverflow(by: counts[1])
    guard !planeOverflow else { throw MetalContractError.residentBlockRangeLayoutOverflow }
    let (blockCount, countOverflow) = plane.multipliedReportingOverflow(by: counts[2])
    guard !countOverflow, blockCount > 0, UInt32(exactly: blockCount) != nil else {
      throw MetalContractError.residentBlockRangeLayoutOverflow
    }
    let (byteCount, byteOverflow) = blockCount.multipliedReportingOverflow(
      by: MemoryLayout<SIMD2<Float>>.stride
    )
    guard !byteOverflow, byteCount > 0 else {
      throw MetalContractError.residentBlockRangeLayoutOverflow
    }
    return MetalResidentBlockRangeLayout(
      blockCountX: counts[0],
      blockCountY: counts[1],
      blockCountZ: counts[2],
      blockCount: blockCount,
      byteCount: byteCount
    )
  }

  /// Bytes the ledger reserves for a layout on `device`: the device's shared
  /// heap size for the range buffer, rounded to the ledger's granularity.
  static func modeledBytes(
    for layout: MetalResidentBlockRangeLayout,
    device: any MTLDevice,
    granularity: UInt64
  ) throws -> UInt64 {
    let model = device.heapBufferSizeAndAlign(
      length: layout.byteCount,
      options: .storageModeShared
    )
    guard let size = UInt64(exactly: model.size) else {
      throw MetalContractError.resourceSizeOverflow
    }
    return try MetalVolumeExecutor.roundedAllocationBytes(size, granularity: granularity)
  }

  /// Returns the ranges of the resident volume the lease borrows, computing,
  /// allocating and reserving them when none exist for `volumeIdentity`. A
  /// range set of another volume is released first; a stale set is never
  /// returned for a volume it was not computed from.
  func prepare(
    lease: MetalResidentVolumeLease,
    volumeIdentity: VoxeliaDigest,
    dimensions: VolumeDimensions,
    device: any MTLDevice,
    ledger: BoundedResourceLedger
  ) async throws -> (buffer: any MTLBuffer, layout: MetalResidentBlockRangeLayout) {
    let layout = try Self.layout(dimensions: dimensions)
    if let existing = lock.withLock({ () -> (any MTLBuffer)? in
      guard self.volumeIdentity == volumeIdentity, self.layout == layout else { return nil }
      return buffer
    }) {
      return (existing, layout)
    }
    try await release(ledger: ledger)
    let (sampleByteCount, sampleOverflow) = dimensions.voxelCount.multipliedReportingOverflow(
      by: MemoryLayout<Float>.stride
    )
    guard !sampleOverflow, sampleByteCount > 0,
          lease.buffer.buffer.length >= sampleByteCount else {
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    let bytes = try Self.modeledBytes(
      for: layout,
      device: device,
      granularity: ledger.budget.allocationGranularityBytes
    )
    let reserved: ResourceReservationPermit
    do {
      reserved = try await ledger.reserve(reservationIdentity, requestedBytes: bytes)
    } catch StorageContractError.resourceBudgetExceeded {
      throw MetalContractError.residentVolumeBudgetExceeded
    }
    guard let allocated = device.makeBuffer(
      length: layout.byteCount,
      options: .storageModeShared
    ) else {
      try await ledger.release(reserved)
      throw MetalContractError.resourceAllocationFailed
    }
    guard let allocatedBytes = UInt64(exactly: allocated.allocatedSize),
          allocatedBytes <= reserved.footprint.accountedBytes else {
      try await ledger.release(reserved)
      throw MetalContractError.residentVolumeAccountingMismatch
    }
    do {
      try unsafe Self.computeRanges(
        residentSamples: lease.buffer.buffer,
        dimensions: dimensions,
        layout: layout,
        into: allocated
      )
    } catch {
      try? await ledger.release(reserved)
      throw error
    }
    lock.withLock {
      buffer = allocated
      permit = reserved
      self.layout = layout
      self.volumeIdentity = volumeIdentity
    }
    return (allocated, layout)
  }

  /// Releases the ranges and their reservation, if any.
  public func release(ledger: BoundedResourceLedger) async throws {
    let released: ResourceReservationPermit? = lock.withLock {
      let current = permit
      buffer = nil
      permit = nil
      layout = nil
      volumeIdentity = nil
      return current
    }
    if let released {
      try await ledger.release(released)
    }
  }

  /// A copy of the allocated ranges in block order, if any.
  func copiedRanges() -> [SIMD2<Float>]? {
    let allocated: (buffer: any MTLBuffer, count: Int)? = lock.withLock {
      guard let buffer, let layout else { return nil }
      return (buffer, layout.blockCount)
    }
    guard let allocated else { return nil }
    let pointer = unsafe allocated.buffer.contents().bindMemory(
      to: SIMD2<Float>.self,
      capacity: allocated.count
    )
    return unsafe Array(UnsafeBufferPointer(start: pointer, count: allocated.count))
  }

  /// Writes the guarded `(minimum, maximum)` of every block's haloed
  /// footprint from the resident samples (x fastest, one `Float` per voxel)
  /// into the range buffer. Excluded voxels carry the quiet-NaN sentinel and
  /// are ignored by bit pattern, never by comparison; a footprint without an
  /// included voxel is written as `excludedRange`.
  @unsafe
  static func computeRanges(
    residentSamples: any MTLBuffer,
    dimensions: VolumeDimensions,
    layout: MetalResidentBlockRangeLayout,
    into destination: any MTLBuffer
  ) throws {
    guard destination.length >= layout.byteCount else {
      throw MetalContractError.resourceSizeOverflow
    }
    let samples = unsafe UnsafeBufferPointer(
      start: residentSamples.contents().bindMemory(
        to: Float.self,
        capacity: dimensions.voxelCount
      ),
      count: dimensions.voxelCount
    )
    let ranges = unsafe UnsafeMutableBufferPointer(
      start: destination.contents().bindMemory(
        to: SIMD2<Float>.self,
        capacity: layout.blockCount
      ),
      count: layout.blockCount
    )
    try unsafe computeRanges(samples: samples, dimensions: dimensions, layout: layout, into: ranges)
  }

  @unsafe
  static func computeRanges(
    samples: UnsafeBufferPointer<Float>,
    dimensions: VolumeDimensions,
    layout: MetalResidentBlockRangeLayout,
    into ranges: UnsafeMutableBufferPointer<SIMD2<Float>>
  ) throws {
    guard samples.count == dimensions.voxelCount,
          ranges.count == layout.blockCount else {
      throw MetalContractError.resourceSizeOverflow
    }
    let edge = blockEdge
    let sentinel = MetalScalarSampleEncoding.excludedBitPattern
    let (sizeX, sizeY, sizeZ) = (dimensions.x, dimensions.y, dimensions.z)
    let (blockCountX, blockCountY, blockCountZ) = (
      layout.blockCountX, layout.blockCountY, layout.blockCountZ
    )
    var xStarts = [Int]()
    var xEnds = [Int]()
    xStarts.reserveCapacity(blockCountX)
    xEnds.reserveCapacity(blockCountX)
    for blockX in 0..<blockCountX {
      xStarts.append(max(0, blockX * edge - 1))
      xEnds.append(min(sizeX, blockX * edge + edge + 1))
    }
    var rowMinimums = [Float](repeating: .greatestFiniteMagnitude, count: blockCountX)
    var rowMaximums = [Float](repeating: -.greatestFiniteMagnitude, count: blockCountX)
    var rowIncluded = [Bool](repeating: false, count: blockCountX)
    for blockZ in 0..<blockCountZ {
      try Task.checkCancellation()
      let zStart = max(0, blockZ * edge - 1)
      let zEnd = min(sizeZ, blockZ * edge + edge + 1)
      for blockY in 0..<blockCountY {
        let yStart = max(0, blockY * edge - 1)
        let yEnd = min(sizeY, blockY * edge + edge + 1)
        for blockX in 0..<blockCountX {
          rowMinimums[blockX] = .greatestFiniteMagnitude
          rowMaximums[blockX] = -.greatestFiniteMagnitude
          rowIncluded[blockX] = false
        }
        for z in zStart..<zEnd {
          for y in yStart..<yEnd {
            let rowBase = (z * sizeY + y) * sizeX
            for blockX in 0..<blockCountX {
              var minimum = rowMinimums[blockX]
              var maximum = rowMaximums[blockX]
              var included = rowIncluded[blockX]
              for x in xStarts[blockX]..<xEnds[blockX] {
                let sample = unsafe samples[rowBase + x]
                if sample.bitPattern == sentinel { continue }
                included = true
                if sample < minimum { minimum = sample }
                if sample > maximum { maximum = sample }
              }
              rowMinimums[blockX] = minimum
              rowMaximums[blockX] = maximum
              rowIncluded[blockX] = included
            }
          }
        }
        let blockRowBase = (blockZ * blockCountY + blockY) * blockCountX
        for blockX in 0..<blockCountX {
          unsafe ranges[blockRowBase + blockX] = rowIncluded[blockX]
            ? guardedRange(minimum: rowMinimums[blockX], maximum: rowMaximums[blockX])
            : excludedRange
        }
      }
    }
  }

  /// Widens an included range by `rangeGuard` of its largest magnitude.
  static func guardedRange(minimum: Float, maximum: Float) -> SIMD2<Float> {
    let margin = max(abs(minimum), abs(maximum)) * rangeGuard
    return SIMD2(minimum - margin, maximum + margin)
  }
}
