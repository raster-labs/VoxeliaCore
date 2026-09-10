// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaStorage

@Suite("PH02 refusal registries")
struct PH02RefusalRegistryTests {
  @Test("Storage refusals have unique stable identities and exhaustive mappings")
  func storageRegistry() {
    #expect(
      Array(StorageRefusalRegistry.all.prefix(3)).map(\.code) == [
        "VOX-STO-001", "VOX-STO-002", "VOX-STO-003",
      ])
    #expect(
      StorageRefusalRegistry.identity(for: .invalidBudget(maximum: -1))
        == StorageRefusalRegistry.all[0])
    #expect(
      StorageRefusalRegistry.identity(for: .budgetExceeded(requested: 2, maximum: 1))
        == StorageRefusalRegistry.all[1])
    #expect(
      StorageRefusalRegistry.identity(for: .indexOutOfBounds(index: 1, upperBound: 1))
        == StorageRefusalRegistry.all[2])
    #expect(Set(StorageRefusalRegistry.all.map(\.code)).count == StorageRefusalRegistry.all.count)
  }

  @Test("Imaging refusals have unique stable identities and exhaustive mappings")
  func imagingRegistry() {
    #expect(
      ImagingRefusalRegistry.all.map(\.code) == [
        "VOX-IMG-001", "VOX-IMG-002", "VOX-IMG-003", "VOX-IMG-004",
        "VOX-IMG-005", "VOX-IMG-006", "VOX-IMG-007", "VOX-IMG-008",
        "VOX-IMG-009", "VOX-IMG-010", "VOX-IMG-011", "VOX-IMG-012",
        "VOX-IMG-013", "VOX-IMG-014", "VOX-IMG-015", "VOX-IMG-016",
        "VOX-IMG-017", "VOX-IMG-018", "VOX-IMG-019", "VOX-IMG-020",
        "VOX-IMG-021", "VOX-IMG-022", "VOX-IMG-023", "VOX-IMG-024", "VOX-IMG-025",
        "VOX-IMG-026", "VOX-IMG-027", "VOX-IMG-028", "VOX-IMG-029", "VOX-IMG-030", "VOX-IMG-031",
        "VOX-IMG-032", "VOX-IMG-033", "VOX-IMG-034", "VOX-IMG-035",
        "VOX-IMG-036", "VOX-IMG-037", "VOX-IMG-038", "VOX-IMG-039", "VOX-IMG-040",
        "VOX-IMG-041", "VOX-IMG-042", "VOX-IMG-043", "VOX-IMG-044",
      ])
    let errors: [ImagingContractError] = [
      .invalidDimension(axis: .x, value: 0),
      .invalidComponentCount(actual: 0),
      .arithmeticOverflow(field: .voxelCount),
      .invalidSignificantBits(bitsStored: 0, highBit: 0, allocatedBits: 8),
      .significantBitsAllocatedMismatch(expected: 8, actual: 16),
      .nonFiniteCalibration,
      .zeroCalibrationSlope,
      .nonFiniteCalibratedValue,
      .nonPositiveSpacing(axis: .x, value: 0),
      .geometryDimensionMismatch,
      .storageByteCountMismatch(expected: 1, actual: 0),
      .indexOutOfBounds(axis: .x, index: 1, upperBound: 1),
      .invalidReductionFactor(axis: .x, value: 0),
      .invalidReductionTarget(value: 0),
      .unsupportedReductionLayout,
      .reductionBudgetExceeded(required: 1, maximum: 0),
      .invalidExclusionPolicy,
      .unsupportedExclusionLayout,
      .exclusionBudgetExceeded(required: 1, maximum: 0),
      .noUnusedStoredValue,
      .invalidAreaReductionAxis,
      .invalidAreaReductionExtent(source: 1, requested: 2),
      .areaReductionArithmeticOverflow,
      .areaReductionExclusionNotRepresentable,
      .areaReductionIncludedMeanExcluded,
      .sourceFieldRequired,
      .invalidImageSequenceLimit,
      .emptyImageSequence,
      .imageSequenceFrameLimitExceeded(requested: 2, maximum: 1),
      .duplicateImageFrameIdentity,
      .invalidImageFrameTime,
      .nonFiniteSamplingCoordinate,
      .samplingComponentInterpretationUnsupported,
      .samplingTransformUnavailable,
      .nonFiniteSampleValue,
      .invalidSamplingGrid,
      .invalidSamplingDepth,
      .invalidSamplingBudget,
      .samplingWorkOverflow,
      .samplingBudgetExceeded(field: .outputBytes, required: 1, maximum: 0),
      .invalidCategoricalLayout, .invalidBinaryMaskPadding, .maskGeometryMismatch, .categoricalSelectionLimitExceeded,
    ]
    #expect(errors.count == ImagingRefusalRegistry.all.count)
    #expect(
      zip(errors, ImagingRefusalRegistry.all).allSatisfy { error, identity in
        ImagingRefusalRegistry.identity(for: error) == identity
      })
    #expect(Set(ImagingRefusalRegistry.all.map(\.code)).count == 44)
  }
}
