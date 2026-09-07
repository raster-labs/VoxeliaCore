// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

/// Presentation-field successor: a scalar volume can be box-reduced by integer
/// factors per axis in the stored-value domain, exclusion-aware, with exact
/// voxel-centre geometry and an identity that binds source and factors.
@Suite("Scalar volume box reduction", .serialized)
struct ScalarVolumeBoxReductionTests {
  @Test("factors validate their range, derive from a target spacing and are identity-aware")
  func factorsContract() throws {
    let factors = try ScalarVolumeReductionFactors(x: 2, y: 2, z: 3)
    #expect(factors.x == 2 && factors.y == 2 && factors.z == 3)
    #expect(!factors.isIdentity)
    #expect(ScalarVolumeReductionFactors.identity.isIdentity)
    let ones = try ScalarVolumeReductionFactors(x: 1, y: 1, z: 1)
    #expect(ones.isIdentity)
    _ = try ScalarVolumeReductionFactors(x: 8, y: 8, z: 8)
    for (x, y, z) in [(0, 1, 1), (1, 9, 1), (1, 1, -2)] {
      #expect(throws: ImagingContractError.self) {
        try ScalarVolumeReductionFactors(x: x, y: y, z: z)
      }
    }
    // A 0.527 mm in-plane, 0.3 mm depth series at a 1.0 mm target: two, two, three.
    let large = try VolumeDimensions(x: 512, y: 512, z: 2_580)
    let thin = try ScalarVolumeReductionFactors.nearest(
      toTargetSpacing: 1.0, for: VoxelSpacing3D(x: 0.527, y: 0.527, z: 0.3), dimensions: large
    )
    #expect(thin.x == 2 && thin.y == 2 && thin.z == 3)
    // A 0.53 mm in-plane, 1.0 mm depth series: two, two, one.
    let thick = try ScalarVolumeReductionFactors.nearest(
      toTargetSpacing: 1.0, for: VoxelSpacing3D(x: 0.53, y: 0.53, z: 1.0), dimensions: large
    )
    #expect(thick.x == 2 && thick.y == 2 && thick.z == 1)
    // Spacing already near the target keeps every axis.
    let near = try ScalarVolumeReductionFactors.nearest(
      toTargetSpacing: 1.0, for: VoxelSpacing3D(x: 0.75, y: 0.75, z: 2.0), dimensions: large
    )
    #expect(near.isIdentity)
    // Very fine spacing saturates at the maximum factor.
    let fine = try ScalarVolumeReductionFactors.nearest(
      toTargetSpacing: 1.0, for: VoxelSpacing3D(x: 0.05, y: 0.05, z: 0.05), dimensions: large
    )
    #expect(fine.x == ScalarVolumeReductionFactors.maximumFactor)
    // A small extent caps the factor so every axis keeps at least two voxels.
    let tiny = try ScalarVolumeReductionFactors.nearest(
      toTargetSpacing: 1.0, for: VoxelSpacing3D(x: 0.5, y: 0.5, z: 0.25),
      dimensions: VolumeDimensions(x: 2, y: 5, z: 9)
    )
    #expect(tiny.x == 1 && tiny.y == 2 && tiny.z == 4)
    #expect(ScalarVolumeReductionFactors.minimumReducedExtent == 2)
    #expect(throws: ImagingContractError.invalidReductionTarget(value: -1)) {
      try ScalarVolumeReductionFactors.nearest(
        toTargetSpacing: -1, for: VoxelSpacing3D(x: 1, y: 1, z: 1), dimensions: large
      )
    }
    for target in [0.0, Double.nan, Double.infinity] {
      #expect(throws: ImagingContractError.self) {
        try ScalarVolumeReductionFactors.nearest(
          toTargetSpacing: target, for: VoxelSpacing3D(x: 1, y: 1, z: 1), dimensions: large
        )
      }
    }
    #expect(ImagingRefusalRegistry.identity(for: .invalidReductionFactor(axis: .x, value: 0)).code == "VOX-IMG-013")
    #expect(ImagingRefusalRegistry.identity(for: .invalidReductionTarget(value: 0)).code == "VOX-IMG-014")
    #expect(ImagingRefusalRegistry.identity(for: .unsupportedReductionLayout).code == "VOX-IMG-015")
    #expect(ImagingRefusalRegistry.identity(for: .reductionBudgetExceeded(required: 1, maximum: 0)).code == "VOX-IMG-016")
  }

  @Test("every output voxel is the rounded mean of its block, partial edges included, with exact geometry")
  func exactAverages() throws {
    let dimensions = try VolumeDimensions(x: 9, y: 7, z: 5)
    var values = [UInt8](repeating: 0, count: dimensions.voxelCount)
    for z in 0..<5 { for y in 0..<7 { for x in 0..<9 {
      values[x + y * 9 + z * 63] = UInt8((x * 31 + y * 17 + z * 53) % 251)
    } } }
    let source = try PH03Fixture.volume(
      dimensions: dimensions,
      values: values,
      origin: FinitePoint3D(x: 10, y: 20, z: 30),
      spacing: VoxelSpacing3D(x: 0.5, y: 0.5, z: 1.0)
    )
    let factors = try ScalarVolumeReductionFactors(x: 2, y: 2, z: 2)
    let reduced = try ScalarVolumeBoxReduction.reduce(source, by: factors, maximumByteCount: 1 << 20)
    let expectedDimensions = try VolumeDimensions(x: 5, y: 4, z: 3)
    let expectedSpacing = try VoxelSpacing3D(x: 1.0, y: 1.0, z: 2.0)
    #expect(reduced.layout.dimensions == expectedDimensions)
    #expect(reduced.layout.encoding == source.layout.encoding)
    #expect(reduced.geometry.spacing == expectedSpacing)
    #expect(abs(reduced.geometry.frame.origin.x - 10.25) < 1e-12)
    #expect(abs(reduced.geometry.frame.origin.y - 20.25) < 1e-12)
    #expect(abs(reduced.geometry.frame.origin.z - 30.5) < 1e-12)
    #expect(reduced.geometry.frame.xAxis == source.geometry.frame.xAxis)
    #expect(reduced.calibration == source.calibration)
    #expect(reduced.polarity == source.polarity)
    var maximumError: Int64 = 0
    for oz in 0..<3 { for oy in 0..<4 { for ox in 0..<5 {
      var sum = 0
      var count = 0
      for z in (oz * 2)..<min(5, oz * 2 + 2) { for y in (oy * 2)..<min(7, oy * 2 + 2) { for x in (ox * 2)..<min(9, ox * 2 + 2) {
        sum += Int(values[x + y * 9 + z * 63]); count += 1
      } } }
      let expected = Int64((Double(sum) / Double(count)).rounded())
      let actual = try reduced.storedInteger(x: ox, y: oy, z: oz)
      maximumError = max(maximumError, abs(actual - expected))
    } } }
    #expect(maximumError == 0)
    // Identity: deterministic, source-bound, factor-bound.
    let again = try ScalarVolumeBoxReduction.reduce(source, by: factors, maximumByteCount: 1 << 20)
    #expect(again.contentIdentity == reduced.contentIdentity)
    #expect(reduced.contentIdentity != source.contentIdentity)
    let other = try ScalarVolumeBoxReduction.reduce(
      source, by: ScalarVolumeReductionFactors(x: 3, y: 1, z: 1), maximumByteCount: 1 << 20
    )
    let otherDimensions = try VolumeDimensions(x: 3, y: 7, z: 5)
    #expect(other.layout.dimensions == otherDimensions)
    #expect(other.contentIdentity != reduced.contentIdentity)
    // Identity factors return the source itself.
    let same = try ScalarVolumeBoxReduction.reduce(source, by: .identity, maximumByteCount: 1)
    #expect(same.contentIdentity == source.contentIdentity)
  }

  @Test("excluded stored values never contribute and a block under half coverage stays excluded")
  func exclusionCoverage() throws {
    let dimensions = try VolumeDimensions(x: 4, y: 2, z: 2)
    let exclusion = try ScalarStoredValueExclusion(inclusiveLowerBound: 250, upperBound: 255)
    // Block A (x 0...1): all eight voxels excluded. Block B (x 2...3): four of
    // eight excluded, the rest 100 and 120 -> mean 110.
    var values = [UInt8](repeating: 255, count: dimensions.voxelCount)
    for z in 0..<2 { for y in 0..<2 {
      values[2 + y * 4 + z * 8] = 100
      values[3 + y * 4 + z * 8] = (y == 0) ? 120 : 255
    } }
    let source = try PH03Fixture.volume(
      dimensions: dimensions, values: values, storedValueExclusion: exclusion
    )
    let reduced = try ScalarVolumeBoxReduction.reduce(
      source, by: ScalarVolumeReductionFactors(x: 2, y: 2, z: 2), maximumByteCount: 1 << 16
    )
    let reducedDimensions = try VolumeDimensions(x: 2, y: 1, z: 1)
    #expect(reduced.layout.dimensions == reducedDimensions)
    let blockA = try reduced.storedInteger(x: 0, y: 0, z: 0)
    #expect(exclusion.excludes(blockA))
    #expect(blockA == 250)
    let blockB = try reduced.storedInteger(x: 1, y: 0, z: 0)
    // Included: y0 rows 100,120 (x2,x3) for both z -> 100,120,100,120 plus y1 x2 = 100 twice => six included of eight.
    #expect(!exclusion.excludes(blockB))
    #expect(blockB == Int64((Double(100 + 120 + 100 + 100 + 120 + 100) / 6).rounded()))
    // Three included of eight: excluded.
    var sparse = [UInt8](repeating: 255, count: dimensions.voxelCount)
    sparse[0] = 10; sparse[1] = 20; sparse[4] = 30
    let sparseSource = try PH03Fixture.volume(
      dimensions: dimensions, values: sparse, storedValueExclusion: exclusion
    )
    let sparseReduced = try ScalarVolumeBoxReduction.reduce(
      sparseSource, by: ScalarVolumeReductionFactors(x: 2, y: 2, z: 2), maximumByteCount: 1 << 16
    )
    let sparseValue = try sparseReduced.storedInteger(x: 0, y: 0, z: 0)
    #expect(exclusion.excludes(sparseValue))
    #expect(reduced.storedValueExclusion == exclusion)
  }

  @Test("signed sixteen-bit values average with their sign")
  func signedSixteenBit() throws {
    let dimensions = try VolumeDimensions(x: 4, y: 1, z: 1)
    let stored: [Int16] = [-1000, 3000, -24, 40]
    var bytes = [UInt8]()
    for value in stored {
      let pattern = UInt16(bitPattern: value)
      bytes.append(UInt8(pattern & 0xFF))
      bytes.append(UInt8(pattern >> 8))
    }
    let layout = try ContiguousVolumeLayout(
      dimensions: dimensions,
      encoding: .signedInteger16,
      components: [.init(interpretation: .scalar)]
    )
    let geometry = try VoxelCenterGeometry(
      dimensions: dimensions,
      origin: FinitePoint3D(x: 0, y: 0, z: 0),
      xDirection: UnitVector3D(x: 1, y: 0, z: 0),
      yDirection: UnitVector3D(x: 0, y: 1, z: 0),
      zDirection: UnitVector3D(x: 0, y: 0, z: 1),
      spacing: VoxelSpacing3D(x: 0.5, y: 1, z: 1),
      requiring: .rightHanded
    )
    let source = try NativeScalarVolume(
      storage: ImmutableByteStorage(copying: bytes, budget: ByteStorageBudget(maximumBytes: bytes.count)),
      layout: layout,
      byteOrder: .littleEndian,
      significantBits: .fullWidth(for: .signedInteger16),
      calibration: .identity,
      polarity: .lowValuesDark,
      geometry: geometry,
      sourceIdentity: VoxeliaOpaqueIdentity(
        domain: VoxeliaDigestDomain("voxelia.tests.box-reduction.signed.v1"),
        canonicalPayload: bytes
      )
    )
    let reduced = try ScalarVolumeBoxReduction.reduce(
      source, by: ScalarVolumeReductionFactors(x: 2, y: 1, z: 1), maximumByteCount: 1 << 16
    )
    let first = try reduced.storedInteger(x: 0, y: 0, z: 0)
    let second = try reduced.storedInteger(x: 1, y: 0, z: 0)
    #expect(first == 1000)
    #expect(second == 8)
    #expect(reduced.geometry.spacing.x == 1.0)
    #expect(abs(reduced.geometry.frame.origin.x - 0.25) < 1e-12)
  }

  @Test("multi-component layouts and over-budget outputs refuse")
  func refusals() throws {
    let dimensions = try VolumeDimensions(x: 4, y: 4, z: 2)
    let values = [UInt8](repeating: 7, count: dimensions.voxelCount)
    let source = try PH03Fixture.volume(dimensions: dimensions, values: values)
    #expect(throws: ImagingContractError.reductionBudgetExceeded(required: 8, maximum: 4)) {
      try ScalarVolumeBoxReduction.reduce(
        source, by: ScalarVolumeReductionFactors(x: 2, y: 2, z: 1), maximumByteCount: 4
      )
    }
    let layout = try ContiguousVolumeLayout(
      dimensions: dimensions,
      encoding: .unsignedInteger8,
      components: [.init(interpretation: .scalar), .init(interpretation: .scalar)]
    )
    let multi = try NativeScalarVolume(
      storage: ImmutableByteStorage(
        copying: [UInt8](repeating: 1, count: layout.byteCount),
        budget: ByteStorageBudget(maximumBytes: layout.byteCount)
      ),
      layout: layout,
      byteOrder: .littleEndian,
      significantBits: .fullWidth(for: .unsignedInteger8),
      calibration: .identity,
      polarity: .lowValuesDark,
      geometry: source.geometry,
      sourceIdentity: source.sourceIdentity
    )
    #expect(throws: ImagingContractError.unsupportedReductionLayout) {
      try ScalarVolumeBoxReduction.reduce(
        multi, by: ScalarVolumeReductionFactors(x: 2, y: 1, z: 1), maximumByteCount: 1 << 16
      )
    }
  }
}
