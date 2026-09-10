// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

public enum MetalContractError: Error, Equatable, Sendable {
  case deviceUnavailable
  case commandQueueUnavailable
  case shaderArtifactMissing
  case shaderManifestInvalid
  case shaderArtifactDigestMismatch
  case shaderEntryPointMissing
  case unsupportedVolumeDimensions
  case unsupportedOutputProfile
  case unsupportedOutputIntent
  case resourceSizeOverflow
  case resourceAllocationFailed
  case commandEncodingFailed
  case commandExecutionFailed
  case gpuTimingUnavailable
  case readbackValueInvalid
  case presentationPipelineUnavailable
  case presentationTargetInactive
  case presentationTargetBusy
  case presentationTargetDescriptorMismatch
  case presentationDeviceMismatch
  case drawableUnavailable
  case drawableIdentifierOverflow
  case drawableTextureMismatch
  case drawableLeaseMismatch
  case presentationCommandEncodingFailed
  case presentedTimeUnavailable
  case presentationTimeout
  case presentationHistoryUnavailable
  case presentationMappingRequiresResidency
  case residentVolumeForeignHandle
  case residentVolumeEvicted
  case residentVolumeMissing
  case residentVolumeDuplicate
  case residentVolumeBudgetExceeded
  case residentVolumeDeviceMismatch
  case residentVolumeSessionClosed
  case residentVolumeContentMismatch
  case residentVolumeAccountingMismatch
  case deviceScalarConversionNotFinite
  case residentBlockRangeLayoutOverflow
  case residentGradientFieldMismatch
  case deviceScalarConversionInexact
  case renderContextDuplicateSession
  case renderContextSessionLimit
  case renderContextOwnsSources
  case deviceClippingNotRepresentable
  case deviceRegionNotRepresentable
  case deviceMaskingNotRepresentable
}
