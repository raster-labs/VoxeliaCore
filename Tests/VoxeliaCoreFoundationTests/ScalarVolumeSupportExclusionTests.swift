// SPDX-License-Identifier: MIT
import Foundation
import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

/// Presentation field support exclusion successor: among the 26-connected
/// components at or above a threshold, only structure that is not the dense
/// primary, holds fewer dense voxels than the minimum, is smaller than the
/// secondary fraction of the primary and spans the field boundary on enough
/// faces is written to the exclusion sentinel; everything else, and every
/// voxel below the threshold, is untouched.
@Suite("Scalar volume support exclusion", .serialized)
struct ScalarVolumeSupportExclusionTests {
  // Fixture: 16 x 12 x 10 field, sentinel 250...255, background 10.
  private static let width = 16
  private static let height = 12
  private static let depth = 10

  private static func index(_ x: Int, _ y: Int, _ z: Int) -> Int {
    x + y * width + z * width * height
  }

  private static func field() -> [UInt8] {
    [UInt8](repeating: 10, count: width * height * depth)
  }

  /// A body: x 2...9, y 2...8, all z (touches the two z faces), soft 120
  /// with a cortical core (x 4...7, y 4...6) at 240.
  private static func addBody(_ values: inout [UInt8]) {
    for z in 0..<depth {
      for y in 2...8 { for x in 2...9 { values[index(x, y, z)] = 120 } }
      for y in 4...6 { for x in 4...7 { values[index(x, y, z)] = 240 } }
    }
  }

  /// A support slab: x 1...7, y 10...11, all z (touches the y and z faces),
  /// composite 150 with no cortical voxel: 140 of 700 candidates.
  private static func addSupport(_ values: inout [UInt8]) {
    for z in 0..<depth { for y in 10...11 { for x in 1...7 { values[index(x, y, z)] = 150 } } }
  }

  private static func volume(_ values: [UInt8]) throws -> NativeScalarVolume {
    try PH03Fixture.volume(
      dimensions: VolumeDimensions(x: width, y: height, z: depth),
      values: values,
      storedValueExclusion: ScalarStoredValueExclusion(inclusiveLowerBound: 250, upperBound: 255)
    )
  }

  private static func policy(
    threshold: Double = 100, dense: Double = 200, minimumDense: Int = 20,
    faces: Int = 2, maximumExcluded: Double = 0.3
  ) throws -> ScalarVolumeSupportExclusionPolicy {
    try ScalarVolumeSupportExclusionPolicy(
      calibratedThreshold: threshold,
      calibratedDenseThreshold: dense,
      minimumDenseVoxelCount: minimumDense,
      minimumBoundaryFaces: faces,
      maximumExcludedFraction: maximumExcluded
    )
  }

  @Test("policy validates every value and is identity-bearing")
  func policyContract() throws {
    let policy = try Self.policy()
    #expect(try Self.policy().contentIdentity == policy.contentIdentity)
    let variants = [
      try Self.policy(threshold: 90), try Self.policy(dense: 210), try Self.policy(minimumDense: 21),
      try Self.policy(faces: 3), try Self.policy(maximumExcluded: 0.35),
    ]
    #expect(Set(variants.map(\.contentIdentity) + [policy.contentIdentity]).count == 6)
    let refused: [() throws -> ScalarVolumeSupportExclusionPolicy] = [
      { try Self.policy(threshold: .nan) }, { try Self.policy(dense: 50) },
      { try Self.policy(minimumDense: 0) }, { try Self.policy(faces: 0) }, { try Self.policy(faces: 7) },
      { try Self.policy(maximumExcluded: 0) }, { try Self.policy(maximumExcluded: .infinity) },
    ]
    for make in refused {
      #expect(throws: ImagingContractError.invalidExclusionPolicy) { try make() }
    }
  }

  @Test("a support slab spanning the field is excluded and the body is untouched")
  func supportExcluded() throws {
    var values = Self.field()
    Self.addBody(&values)
    Self.addSupport(&values)
    let source = try Self.volume(values)
    let outcome = try ScalarVolumeSupportExclusion.exclude(
      source, policy: Self.policy(), maximumVoxelCount: 1 << 20
    )
    guard case .applied(let volume, let report) = outcome else {
      Issue.record("expected an applied exclusion, got \(outcome)")
      return
    }
    #expect(report.componentCount == 2)
    #expect(report.primaryVoxelCount == 8 * 7 * Self.depth)
    #expect(report.primaryDenseVoxelCount == 4 * 3 * Self.depth)
    #expect(report.excludedComponentCount == 1)
    #expect(report.excludedVoxelCount == 7 * 2 * Self.depth)
    #expect(report.largestExcludedVoxelCount == report.excludedVoxelCount)
    #expect(report.retainedComponentCount == 1)
    #expect(report.adoptedSentinelStoredValue == nil)
    #expect(abs(report.excludedFraction - 140.0 / 700.0) < 1e-12)
    #expect(try volume.storedInteger(x: 5, y: 10, z: 3) == 250)
    #expect(try volume.storedInteger(x: 3, y: 3, z: 3) == 120)
    #expect(try volume.storedInteger(x: 5, y: 5, z: 3) == 240)
    #expect(try volume.storedInteger(x: 0, y: 0, z: 0) == 10)
    #expect(volume.layout == source.layout)
    #expect(volume.geometry == source.geometry)
    #expect(volume.storedValueExclusion == source.storedValueExclusion)
    #expect(volume.contentIdentity != source.contentIdentity)
    let again = try ScalarVolumeSupportExclusion.exclude(
      source, policy: Self.policy(), maximumVoxelCount: 1 << 20
    )
    #expect(again == outcome)
  }

  @Test("isolated objects, bone-bearing structure and comparable structure are retained")
  func retentionRules() throws {
    // An isolated object (a nodule) touches no face: retained.
    var values = Self.field()
    Self.addBody(&values)
    Self.addSupport(&values)
    values[Self.index(12, 4, 5)] = 130
    values[Self.index(13, 4, 5)] = 130
    let nodule = try ScalarVolumeSupportExclusion.exclude(
      Self.volume(values), policy: Self.policy(), maximumVoxelCount: 1 << 20
    )
    #expect(nodule.report.componentCount == 3)
    #expect(nodule.report.excludedComponentCount == 1)
    #expect(try nodule.volume?.storedInteger(x: 12, y: 4, z: 5) == 130)
    // A slab with enough dense voxels (an implant, a limb with bone) spans
    // the field but is retained.
    var dense = Self.field()
    Self.addBody(&dense)
    Self.addSupport(&dense)
    for z in 0..<Self.depth { for x in 1...7 { dense[Self.index(x, 10, z)] = 240 } }
    let implant = try ScalarVolumeSupportExclusion.exclude(
      Self.volume(dense), policy: Self.policy(), maximumVoxelCount: 1 << 20
    )
    guard case .declined(let reason, let report) = implant else {
      Issue.record("expected a decline"); return
    }
    #expect(reason == .nothingToExclude)
    #expect(report.excludedComponentCount == 0)
    #expect(report.retainedComponentCount == 2)
    // The primary is the component with the most dense voxels, not the
    // largest: a small body beside a large support keeps its identity.
    var small = Self.field()
    Self.addSupport(&small)
    for z in 3...6 { for y in 3...5 { for x in 3...5 { small[Self.index(x, y, z)] = 240 } } }
    for z in 0..<Self.depth { small[Self.index(4, 4, z)] = 240 }
    // With the default bound the large support beside a small body is left
    // visible (the exclusion would remove 77 % of structure); with a wider
    // bound the dense anchor, not the size, names the primary.
    let bounded = try ScalarVolumeSupportExclusion.exclude(
      Self.volume(small), policy: Self.policy(minimumDense: 10), maximumVoxelCount: 1 << 20
    )
    if case .declined(let why, let report) = bounded {
      #expect(why == .excludedShareAboveBound)
      #expect(report.primaryDenseVoxelCount == 36 + 6)
    } else { Issue.record("expected the share bound to keep the support visible") }
    let anchored = try ScalarVolumeSupportExclusion.exclude(
      Self.volume(small), policy: Self.policy(minimumDense: 10, maximumExcluded: 0.9),
      maximumVoxelCount: 1 << 20
    )
    guard case .applied(_, let anchoredReport) = anchored else {
      Issue.record("expected the support to be excluded beside a small dense body"); return
    }
    #expect(anchoredReport.primaryDenseVoxelCount == 36 + 6)
    #expect(anchoredReport.excludedVoxelCount == 7 * 2 * Self.depth)
    // Diagonal-only contact joins structure (26-connectivity).
    var diagonal = Self.field()
    Self.addBody(&diagonal)
    Self.addSupport(&diagonal)
    diagonal[Self.index(8, 9, 5)] = 150
    let joined = try ScalarVolumeSupportExclusion.exclude(
      Self.volume(diagonal), policy: Self.policy(), maximumVoxelCount: 1 << 20
    )
    #expect(joined.report.componentCount == 1)
    if case .declined(let why, _) = joined { #expect(why == .nothingToExclude) } else {
      Issue.record("expected diagonal contact to join the support to the body")
    }
  }

  @Test("declines leave the field untouched and refusals are typed")
  func declinesAndRefusals() throws {
    var values = Self.field()
    Self.addBody(&values)
    Self.addSupport(&values)
    let source = try Self.volume(values)
    // Excluded share above the bound declines.
    let bounded = try ScalarVolumeSupportExclusion.exclude(
      source, policy: Self.policy(maximumExcluded: 0.3), maximumVoxelCount: 1 << 20
    )
    #expect(bounded.volume != nil)
    let tight = try ScalarVolumeSupportExclusion.exclude(
      source, policy: Self.policy(maximumExcluded: 0.15), maximumVoxelCount: 1 << 20
    )
    if case .declined(let why, let report) = tight {
      #expect(why == .excludedShareAboveBound)
      #expect(report.excludedVoxelCount == 140)
    } else { Issue.record("expected a decline above the bound") }
    // No dense anchor declines.
    let anchorless = try ScalarVolumeSupportExclusion.exclude(
      source, policy: Self.policy(minimumDense: 1_000), maximumVoxelCount: 1 << 20
    )
    if case .declined(let why, _) = anchorless { #expect(why == .noDenseAnchor) } else {
      Issue.record("expected a decline without a dense anchor")
    }
    // No candidate declines.
    let empty = try ScalarVolumeSupportExclusion.exclude(
      source, policy: Self.policy(threshold: 245, dense: 246), maximumVoxelCount: 1 << 20
    )
    if case .declined(let why, _) = empty { #expect(why == .noCandidate) } else {
      Issue.record("expected a decline without candidates")
    }
    // No sentinel declines unless adoption is permitted, in which case the
    // unused value below the minimum is adopted and written.
    let plain = try PH03Fixture.volume(
      dimensions: VolumeDimensions(x: Self.width, y: Self.height, z: Self.depth), values: values
    )
    let unsupported = try ScalarVolumeSupportExclusion.exclude(
      plain, policy: Self.policy(), maximumVoxelCount: 1 << 20
    )
    if case .declined(let why, _) = unsupported { #expect(why == .noExclusionSentinel) } else {
      Issue.record("expected a decline without a sentinel")
    }
    let adopted = try ScalarVolumeSupportExclusion.exclude(
      plain, policy: Self.policy(), maximumVoxelCount: 1 << 20, adoptingSentinelWhenNeeded: true
    )
    guard case .applied(let adoptedVolume, let adoptedReport) = adopted else {
      Issue.record("expected the sentinel to be adopted and the support excluded"); return
    }
    #expect(adoptedReport.adoptedSentinelStoredValue == 9)
    #expect(adoptedVolume.storedValueExclusion.lowerBound == 9)
    #expect(adoptedVolume.storedValueExclusion.upperBound == 9)
    #expect(try adoptedVolume.storedInteger(x: 5, y: 10, z: 3) == 9)
    #expect(try adoptedVolume.storedInteger(x: 3, y: 3, z: 3) == 120)
    #expect(adoptedReport.excludedVoxelCount == 140)
    // A source with nothing to exclude is never given a sentinel.
    var lone = Self.field()
    Self.addBody(&lone)
    let loneVolume = try PH03Fixture.volume(
      dimensions: VolumeDimensions(x: Self.width, y: Self.height, z: Self.depth), values: lone
    )
    let untouched = try ScalarVolumeSupportExclusion.exclude(
      loneVolume, policy: Self.policy(), maximumVoxelCount: 1 << 20, adoptingSentinelWhenNeeded: true
    )
    if case .declined(let why, let report) = untouched {
      #expect(why == .nothingToExclude)
      #expect(report.adoptedSentinelStoredValue == nil)
    } else { Issue.record("expected a decline with the field untouched") }
    // A field below the minimum extent declines.
    let tiny = try PH03Fixture.volume(
      dimensions: VolumeDimensions(x: 4, y: 4, z: 4),
      values: [UInt8](repeating: 120, count: 64),
      storedValueExclusion: ScalarStoredValueExclusion(inclusiveLowerBound: 250, upperBound: 255)
    )
    let small = try ScalarVolumeSupportExclusion.exclude(
      tiny, policy: Self.policy(), maximumVoxelCount: 1 << 20
    )
    if case .declined(let why, _) = small { #expect(why == .fieldTooSmall) } else {
      Issue.record("expected a decline for a tiny field")
    }
    // Over budget refuses before any work.
    #expect(throws: ImagingContractError.self) {
      try ScalarVolumeSupportExclusion.exclude(source, policy: Self.policy(), maximumVoxelCount: 100)
    }
    let registry = ImagingRefusalRegistry.all
    #expect(registry.count == 44)
    #expect(registry.last?.code == "VOX-IMG-044")
    #expect(ImagingRefusalRegistry.identity(for: .invalidExclusionPolicy).code == "VOX-IMG-017")
    #expect(ImagingRefusalRegistry.identity(for: .unsupportedExclusionLayout).code == "VOX-IMG-018")
    #expect(
      ImagingRefusalRegistry.identity(for: .exclusionBudgetExceeded(required: 1, maximum: 0)).code
        == "VOX-IMG-019"
    )
    #expect(ScalarVolumeSupportExclusion.minimumFieldExtent == 8)
  }
}
