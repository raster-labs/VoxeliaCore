// SPDX-License-Identifier: MIT

import VoxeliaCore

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

public enum MetalRefusalRegistry {
  public static let all: [VoxeliaRefusalIdentity] = [
    row("001", .operational, "deviceUnavailable"),
    row("002", .operational, "commandQueueUnavailable"),
    row("003", .safety, "shaderArtifactMissing"),
    row("004", .safety, "shaderManifestInvalid"),
    row("005", .safety, "shaderArtifactDigestMismatch"),
    row("006", .safety, "shaderEntryPointMissing"),
    row("007", .operational, "unsupportedVolumeDimensions"),
    row("008", .operational, "unsupportedOutputProfile"),
    row("009", .operational, "unsupportedOutputIntent"),
    row("010", .safety, "resourceSizeOverflow"),
    row("011", .operational, "resourceAllocationFailed"),
    row("012", .operational, "commandEncodingFailed"),
    row("013", .operational, "commandExecutionFailed"),
    row("014", .operational, "gpuTimingUnavailable"),
    row("015", .safety, "readbackValueInvalid"),
    row("016", .safety, "presentationPipelineUnavailable"),
    row("017", .operational, "presentationTargetInactive"),
    row("018", .operational, "presentationTargetBusy"),
    row("019", .safety, "presentationTargetDescriptorMismatch"),
    row("020", .safety, "presentationDeviceMismatch"),
    row("021", .operational, "drawableUnavailable"),
    row("022", .safety, "drawableIdentifierOverflow"),
    row("023", .safety, "drawableTextureMismatch"),
    row("024", .safety, "drawableLeaseMismatch"),
    row("025", .operational, "presentationCommandEncodingFailed"),
    row("026", .operational, "presentedTimeUnavailable"),
    row("027", .operational, "presentationTimeout"),
    row("028", .safety, "residentVolumeForeignHandle"),
    row("029", .operational, "residentVolumeEvicted"),
    row("030", .operational, "residentVolumeMissing"),
    row("031", .operational, "residentVolumeDuplicate"),
    row("032", .operational, "residentVolumeBudgetExceeded"),
    row("033", .safety, "residentVolumeDeviceMismatch"),
    row("034", .operational, "residentVolumeSessionClosed"),
    row("035", .safety, "residentVolumeContentMismatch"),
    row("036", .safety, "residentVolumeAccountingMismatch"),
    row("037", .safety, "deviceScalarConversionNotFinite"),
    row("038", .safety, "presentationHistoryUnavailable"),
    row("039", .safety, "presentationMappingRequiresResidency"),
    row("040", .operational, "residentBlockRangeLayoutOverflow"),
    row("041", .operational, "residentGradientFieldMismatch"),
    row("042", .operational, "deviceScalarConversionInexact"),
    row("043", .operational, "renderContextDuplicateSession"),
    row("044", .operational, "renderContextSessionLimit"),
    row("045", .operational, "renderContextOwnsSources"),
    row("046", .operational, "deviceRegionNotRepresentable"),
    row("047", .operational, "deviceClippingNotRepresentable"),
    row("048", .operational, "deviceMaskingNotRepresentable"),
  ]

  public static func identity(for error: MetalContractError) -> VoxeliaRefusalIdentity {
    switch error {
    case .deviceUnavailable: all[0]
    case .commandQueueUnavailable: all[1]
    case .shaderArtifactMissing: all[2]
    case .shaderManifestInvalid: all[3]
    case .shaderArtifactDigestMismatch: all[4]
    case .shaderEntryPointMissing: all[5]
    case .unsupportedVolumeDimensions: all[6]
    case .unsupportedOutputProfile: all[7]
    case .unsupportedOutputIntent: all[8]
    case .resourceSizeOverflow: all[9]
    case .resourceAllocationFailed: all[10]
    case .commandEncodingFailed: all[11]
    case .commandExecutionFailed: all[12]
    case .gpuTimingUnavailable: all[13]
    case .readbackValueInvalid: all[14]
    case .presentationPipelineUnavailable: all[15]
    case .presentationTargetInactive: all[16]
    case .presentationTargetBusy: all[17]
    case .presentationTargetDescriptorMismatch: all[18]
    case .presentationDeviceMismatch: all[19]
    case .drawableUnavailable: all[20]
    case .drawableIdentifierOverflow: all[21]
    case .drawableTextureMismatch: all[22]
    case .drawableLeaseMismatch: all[23]
    case .presentationCommandEncodingFailed: all[24]
    case .presentedTimeUnavailable: all[25]
    case .presentationTimeout: all[26]
    case .residentVolumeForeignHandle: all[27]
    case .residentVolumeEvicted: all[28]
    case .residentVolumeMissing: all[29]
    case .residentVolumeDuplicate: all[30]
    case .residentVolumeBudgetExceeded: all[31]
    case .residentVolumeDeviceMismatch: all[32]
    case .residentVolumeSessionClosed: all[33]
    case .residentVolumeContentMismatch: all[34]
    case .residentVolumeAccountingMismatch: all[35]
    case .deviceScalarConversionNotFinite: all[36]
    case .presentationHistoryUnavailable: all[37]
    case .presentationMappingRequiresResidency: all[38]
    case .residentBlockRangeLayoutOverflow: all[39]
    case .residentGradientFieldMismatch: all[40]
    case .deviceScalarConversionInexact: all[41]
    case .renderContextDuplicateSession: all[42]
    case .renderContextSessionLimit: all[43]
    case .renderContextOwnsSources: all[44]
    case .deviceRegionNotRepresentable: all[45]
    case .deviceClippingNotRepresentable: all[46]
    case .deviceMaskingNotRepresentable: all[47]
    }
  }

  private static func row(
    _ suffix: String,
    _ severity: VoxeliaRefusalSeverity,
    _ caseName: String
  ) -> VoxeliaRefusalIdentity {
    VoxeliaRefusalIdentity(
      code: "VOX-MTL-\(suffix)",
      severity: severity,
      typeName: "MetalContractError",
      caseName: caseName
    )
  }
}
