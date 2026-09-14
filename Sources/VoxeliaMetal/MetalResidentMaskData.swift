// SPDX-License-Identifier: MIT

@unsafe @preconcurrency import Metal
import VoxeliaCore
import VoxeliaImaging
import VoxeliaRendering

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// Source-neutral upload contract used by the one residency owner. Validation
/// and fill never publish buffers; the owner reserves and joins their lifetime.
protocol MetalResidentUploadSource: Sendable {
  var identity: VoxeliaDigest { get }
  var byteCount: Int { get }
  func validateValues() throws
  @unsafe func fill(_ buffer: any MTLBuffer) throws
}

extension MetalScalarFieldSource: MetalResidentUploadSource {}

struct MetalVolumeMaskSource: MetalResidentUploadSource {
  let data: RenderVolumeMaskData
  var identity: VoxeliaDigest { data.contentIdentity }
  var byteCount: Int { data.packedByteCount }

  func validateValues() throws {
    try Task.checkCancellation()
    let size = data.geometry.dimensions
    guard [size.x, size.y, size.z].allSatisfy({ (1...8_388_608).contains($0) }),
      UInt32(exactly: size.voxelCount) != nil, UInt32(exactly: byteCount) != nil,
      data.masks.count <= 16_777_216 else { throw MetalContractError.unsupportedVolumeDimensions }
  }

  @unsafe func fill(_ buffer: any MTLBuffer) throws {
    guard buffer.length >= byteCount else { throw MetalContractError.resourceAllocationFailed }
    let pointer = unsafe buffer.contents().bindMemory(to: UInt8.self, capacity: byteCount)
    var offset = 0
    for mask in data.masks {
      for index in 0..<mask.storage.count {
        if index.isMultiple(of: 4096) { try Task.checkCancellation() }
        unsafe pointer[offset + index] = try mask.storage.byte(at: index)
      }
      offset += mask.storage.count
    }
    try Task.checkCancellation()
  }
}

/// A typed, generation-bound handle to packed mask data. Appearance and camera
/// are absent from its identity; eviction revokes use without retaining a buffer.
public struct MetalResidentMaskDataHandle: Hashable, Sendable {
  public let contentIdentity: VoxeliaDigest
  let residencyIdentity: MetalVolumeResidencyIdentity
  let dataIdentity: VoxeliaDigest
  let generation: UInt64
  let deviceRegistryID: UInt64

  init(residencyIdentity: MetalVolumeResidencyIdentity, dataIdentity: VoxeliaDigest,
    generation: UInt64, deviceRegistryID: UInt64) throws {
    self.residencyIdentity = residencyIdentity
    self.dataIdentity = dataIdentity
    self.generation = generation
    self.deviceRegistryID = deviceRegistryID
    var encoder = CanonicalDigestEncoder(domain: try VoxeliaDigestDomain("voxelia.metal.resident-mask-data.v1"))
    encoder.append(residencyIdentity.digest)
    encoder.append(dataIdentity)
    encoder.append(generation)
    encoder.append(deviceRegistryID)
    contentIdentity = encoder.finalize()
  }

  var resourceIdentity: MetalResidentResourceIdentity {
    .init(slot: .maskData(dataIdentity), contentIdentity: contentIdentity,
      residencyIdentity: residencyIdentity, inputIdentity: dataIdentity,
      generation: generation, deviceRegistryID: deviceRegistryID)
  }
}

struct MetalResidentMaskDataUseToken: Hashable, Sendable {
  let residencyIdentity: MetalVolumeResidencyIdentity
  let handle: MetalResidentMaskDataHandle
  let useIdentity: UInt64
}

struct MetalResidentMaskDataLease: @unchecked Sendable {
  let useToken: MetalResidentMaskDataUseToken
  let buffer: MetalResidentBufferBox
  let actualAllocatedBytes: UInt64
}
