// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum ImagingRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", .operational, "invalidDimension"),
        row("002", .operational, "invalidComponentCount"),
        row("003", .operational, "arithmeticOverflow"),
        row("004", .safety, "invalidSignificantBits"),
        row("005", .safety, "significantBitsAllocatedMismatch"),
        row("006", .safety, "nonFiniteCalibration"),
        row("007", .safety, "zeroCalibrationSlope"),
        row("008", .safety, "nonFiniteCalibratedValue"),
        row("009", .safety, "nonPositiveSpacing"),
        row("010", .safety, "geometryDimensionMismatch"),
        row("011", .safety, "storageByteCountMismatch"),
        row("012", .operational, "indexOutOfBounds"),
        row("013", .operational, "invalidReductionFactor"),
        row("014", .operational, "invalidReductionTarget"),
        row("015", .safety, "unsupportedReductionLayout"),
        row("016", .safety, "reductionBudgetExceeded"),
        row("017", .operational, "invalidExclusionPolicy"),
        row("018", .safety, "unsupportedExclusionLayout"),
        row("019", .safety, "exclusionBudgetExceeded"),
        row("020", .safety, "noUnusedStoredValue"),
        row("021", .operational, "invalidAreaReductionAxis"),
        row("022", .operational, "invalidAreaReductionExtent"),
        row("023", .safety, "areaReductionArithmeticOverflow"),
        row("024", .safety, "areaReductionExclusionNotRepresentable"),
        row("025", .safety, "areaReductionIncludedMeanExcluded"),
        row("026", .safety, "sourceFieldRequired"),
        row("027", .operational, "invalidImageSequenceLimit"),
        row("028", .operational, "emptyImageSequence"),
        row("029", .safety, "imageSequenceFrameLimitExceeded"),
        row("030", .safety, "duplicateImageFrameIdentity"),
        row("031", .operational, "invalidImageFrameTime"),
        row("032", .safety, "nonFiniteSamplingCoordinate"),
        row("033", .safety, "samplingComponentInterpretationUnsupported"),
        row("034", .safety, "samplingTransformUnavailable"),
        row("035", .safety, "nonFiniteSampleValue"),
        row("036", .safety, "invalidSamplingGrid"),
        row("037", .safety, "invalidSamplingDepth"),
        row("038", .safety, "invalidSamplingBudget"),
        row("039", .safety, "samplingWorkOverflow"),
        row("040", .safety, "samplingBudgetExceeded"),
        row("041", .safety, "invalidCategoricalLayout"),
        row("042", .safety, "invalidBinaryMaskPadding"),
        row("043", .safety, "maskGeometryMismatch"),
        row("044", .safety, "categoricalSelectionLimitExceeded"),
    ]

    public static func identity(for error: ImagingContractError) -> VoxeliaRefusalIdentity {
        switch error {
        case .invalidDimension: all[0]
        case .invalidComponentCount: all[1]
        case .arithmeticOverflow: all[2]
        case .invalidSignificantBits: all[3]
        case .significantBitsAllocatedMismatch: all[4]
        case .nonFiniteCalibration: all[5]
        case .zeroCalibrationSlope: all[6]
        case .nonFiniteCalibratedValue: all[7]
        case .nonPositiveSpacing: all[8]
        case .geometryDimensionMismatch: all[9]
        case .storageByteCountMismatch: all[10]
        case .indexOutOfBounds: all[11]
        case .invalidReductionFactor: all[12]
        case .invalidReductionTarget: all[13]
        case .unsupportedReductionLayout: all[14]
        case .reductionBudgetExceeded: all[15]
        case .invalidExclusionPolicy: all[16]
        case .unsupportedExclusionLayout: all[17]
        case .exclusionBudgetExceeded: all[18]
        case .noUnusedStoredValue: all[19]
        case .invalidAreaReductionAxis: all[20]
        case .invalidAreaReductionExtent: all[21]
        case .areaReductionArithmeticOverflow: all[22]
        case .areaReductionExclusionNotRepresentable: all[23]
        case .areaReductionIncludedMeanExcluded: all[24]
        case .sourceFieldRequired: all[25]
        case .invalidImageSequenceLimit: all[26]
        case .emptyImageSequence: all[27]
        case .imageSequenceFrameLimitExceeded: all[28]
        case .duplicateImageFrameIdentity: all[29]
        case .invalidImageFrameTime: all[30]
        case .nonFiniteSamplingCoordinate: all[31]
        case .samplingComponentInterpretationUnsupported: all[32]
        case .samplingTransformUnavailable: all[33]
        case .nonFiniteSampleValue: all[34]
        case .invalidSamplingGrid: all[35]
        case .invalidSamplingDepth: all[36]
        case .invalidSamplingBudget: all[37]
        case .samplingWorkOverflow: all[38]
        case .samplingBudgetExceeded: all[39]
        case .invalidCategoricalLayout: all[40]
        case .invalidBinaryMaskPadding: all[41]
        case .maskGeometryMismatch: all[42]
        case .categoricalSelectionLimitExceeded: all[43]
        }
    }

    private static func row(
        _ suffix: String,
        _ severity: VoxeliaRefusalSeverity,
        _ caseName: String
    ) -> VoxeliaRefusalIdentity {
        VoxeliaRefusalIdentity(
            code: "VOX-IMG-\(suffix)",
            severity: severity,
            typeName: "ImagingContractError",
            caseName: caseName
        )
    }
}
