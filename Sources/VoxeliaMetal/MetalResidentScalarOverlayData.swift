// SPDX-License-Identifier: MIT

import VoxeliaCore
import VoxeliaStorage

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif
#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

/// A revocable, generation-bound reference to immutable scalar/assessment data.
/// No appearance, presentation order or GPU object is retained by the handle.
public struct MetalResidentScalarOverlayDataHandle: Hashable, Sendable {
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
    var encoder = CanonicalDigestEncoder(domain: try .init("voxelia.metal.resident-scalar-overlay.v1"))
    encoder.append(residencyIdentity.digest)
    encoder.append(dataIdentity)
    encoder.append(generation)
    encoder.append(deviceRegistryID)
    contentIdentity = encoder.finalize()
  }

  var resourceIdentity: MetalResidentResourceIdentity {
    .init(slot: .scalarOverlayData(dataIdentity), contentIdentity: contentIdentity,
      residencyIdentity: residencyIdentity, inputIdentity: dataIdentity,
      generation: generation, deviceRegistryID: deviceRegistryID)
  }
}

struct MetalResidentScalarOverlayDataUseToken: Hashable, Sendable {
  let residencyIdentity: MetalVolumeResidencyIdentity
  let handle: MetalResidentScalarOverlayDataHandle
  let useIdentity: UInt64
}

struct MetalResidentScalarOverlayDataLease: @unchecked Sendable {
  let useToken: MetalResidentScalarOverlayDataUseToken
  let buffer: MetalResidentBufferBox
  let actualAllocatedBytes: UInt64
}

extension MetalVolumeExecutor {
  func acquirePlaneOverlayUse(_ plan: MetalScalarOverlayPlan?, handle: MetalResidentScalarOverlayDataHandle?,
    residency: MetalVolumeResidency, ledger: BoundedResourceLedger) async throws -> MetalResidentScalarOverlayDataUseToken? {
    guard let plan else {
      guard handle == nil else { throw MetalContractError.residentVolumeContentMismatch }
      return nil
    }
    guard let handle else { throw MetalContractError.residentVolumeMissing }
    return try await residency.acquire(handle, expectedDataIdentity: plan.source.identity,
      expectedDeviceRegistryID: deviceRegistryID, expectedLedgerIdentity: ledger.ledgerIdentity)
  }
}
