// SPDX-License-Identifier: MIT

import VoxeliaCore

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// A published scalar source, independent of a plane's grid and display state.
/// The residency owner controls its lifetime; copying a handle does not create
/// another allocation or retain an evicted resource. No GPU object is exposed.
public struct MetalResidentScalarFieldHandle: Hashable, Sendable {
  public let contentIdentity: VoxeliaDigest
  let residencyIdentity: MetalVolumeResidencyIdentity
  let sourceIdentity: VoxeliaDigest
  let generation: UInt64
  let deviceRegistryID: UInt64

  init(
    residencyIdentity: MetalVolumeResidencyIdentity, sourceIdentity: VoxeliaDigest,
    generation: UInt64, deviceRegistryID: UInt64
  ) throws {
    self.residencyIdentity = residencyIdentity
    self.sourceIdentity = sourceIdentity
    self.generation = generation
    self.deviceRegistryID = deviceRegistryID
    var encoder = CanonicalDigestEncoder(
      domain: try VoxeliaDigestDomain("voxelia.metal.resident-scalar-field-handle.v1"))
    encoder.append(residencyIdentity.digest)
    encoder.append(sourceIdentity)
    encoder.append(generation)
    encoder.append(deviceRegistryID)
    contentIdentity = encoder.finalize()
  }
}

enum MetalResidentResourceSlot: Hashable, Sendable {
  case volume
  case scalarField(VoxeliaDigest)
  case maskData(VoxeliaDigest)
  case scalarOverlayData(VoxeliaDigest)
}

/// Type-erased binding used only by the single resource owner. Public handles
/// remain distinct; a scalar field can never be substituted as a volume handle.
struct MetalResidentResourceIdentity: Hashable, Sendable {
  let slot: MetalResidentResourceSlot
  let contentIdentity: VoxeliaDigest
  let residencyIdentity: MetalVolumeResidencyIdentity
  let inputIdentity: VoxeliaDigest
  let generation: UInt64
  let deviceRegistryID: UInt64
}

extension MetalResidentVolumeHandle {
  var resourceIdentity: MetalResidentResourceIdentity {
    .init(
      slot: .volume, contentIdentity: contentIdentity, residencyIdentity: residencyIdentity,
      inputIdentity: volumeIdentity, generation: generation, deviceRegistryID: deviceRegistryID)
  }
}

extension MetalResidentScalarFieldHandle {
  var resourceIdentity: MetalResidentResourceIdentity {
    .init(
      slot: .scalarField(sourceIdentity), contentIdentity: contentIdentity,
      residencyIdentity: residencyIdentity, inputIdentity: sourceIdentity,
      generation: generation, deviceRegistryID: deviceRegistryID)
  }
}

struct MetalResidentScalarFieldUseToken: Hashable, Sendable {
  let residencyIdentity: MetalVolumeResidencyIdentity
  let handle: MetalResidentScalarFieldHandle
  let useIdentity: UInt64
}

struct MetalResidentScalarFieldLease: @unchecked Sendable {
  let useToken: MetalResidentScalarFieldUseToken
  let buffer: MetalResidentBufferBox
  let actualAllocatedBytes: UInt64
}
