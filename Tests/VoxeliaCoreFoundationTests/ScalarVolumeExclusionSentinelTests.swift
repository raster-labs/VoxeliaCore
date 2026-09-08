// SPDX-License-Identifier: MIT
import Foundation
import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

/// A volume without a stored-value exclusion range adopts an unused stored
/// value as its sentinel; bytes are shared and unchanged.
@Suite("Scalar volume exclusion sentinel", .serialized)
struct ScalarVolumeExclusionSentinelTests {
  @Test("an unused value below the minimum becomes the sentinel and bytes are shared")
  func adoptsBelowMinimum() throws {
    let dimensions = try VolumeDimensions(x: 4, y: 3, z: 2)
    let values: [UInt8] = (0..<24).map { UInt8(40 + $0 * 5) }
    let source = try PH03Fixture.volume(dimensions: dimensions, values: values)
    #expect(source.storedValueExclusion.lowerBound == nil)
    let adoption = try ScalarVolumeExclusionSentinel.adopt(source, maximumVoxelCount: 1 << 20)
    #expect(adoption.adoptedStoredValue == 39)
    #expect(adoption.observedMinimum == 40)
    #expect(adoption.observedMaximum == 155)
    #expect(adoption.volume.storedValueExclusion.lowerBound == 39)
    #expect(adoption.volume.storedValueExclusion.upperBound == 39)
    #expect(adoption.volume.storage == source.storage)
    #expect(adoption.volume.layout == source.layout)
    #expect(adoption.volume.geometry == source.geometry)
    #expect(adoption.volume.contentIdentity != source.contentIdentity)
    #expect(try adoption.volume.storedInteger(x: 1, y: 0, z: 0) == 45)
    #expect(!adoption.volume.storedValueExclusion.excludes(45))
    #expect(adoption.volume.storedValueExclusion.excludes(39))
    let again = try ScalarVolumeExclusionSentinel.adopt(source, maximumVoxelCount: 1 << 20)
    #expect(again.volume.contentIdentity == adoption.volume.contentIdentity)
    // A volume that already excludes is returned as it is.
    let excluding = try PH03Fixture.volume(
      dimensions: dimensions, values: values,
      storedValueExclusion: ScalarStoredValueExclusion(inclusiveLowerBound: 250, upperBound: 255)
    )
    let kept = try ScalarVolumeExclusionSentinel.adopt(excluding, maximumVoxelCount: 1 << 20)
    #expect(kept.adoptedStoredValue == nil)
    #expect(kept.volume == excluding)
  }

  @Test("a value above the maximum is used when the minimum is representable and a full range refuses")
  func adoptsAboveMaximumOrRefuses() throws {
    let dimensions = try VolumeDimensions(x: 2, y: 2, z: 2)
    // Eight-bit unsigned: minimum 0 is the representable floor, so the
    // sentinel is one above the observed maximum.
    let low: [UInt8] = [0, 3, 7, 9, 0, 2, 5, 8]
    let source = try PH03Fixture.volume(dimensions: dimensions, values: low)
    let adoption = try ScalarVolumeExclusionSentinel.adopt(source, maximumVoxelCount: 1 << 20)
    #expect(adoption.adoptedStoredValue == 10)
    // Values spanning the whole representable range refuse.
    let full: [UInt8] = [0, 255, 1, 2, 3, 4, 5, 6]
    let spanning = try PH03Fixture.volume(dimensions: dimensions, values: full)
    #expect(throws: ImagingContractError.noUnusedStoredValue) {
      try ScalarVolumeExclusionSentinel.adopt(spanning, maximumVoxelCount: 1 << 20)
    }
    #expect(throws: ImagingContractError.self) {
      try ScalarVolumeExclusionSentinel.adopt(source, maximumVoxelCount: 4)
    }
    #expect(ImagingRefusalRegistry.identity(for: .noUnusedStoredValue).code == "VOX-IMG-020")
    #expect(ImagingRefusalRegistry.all.count == 40)
  }
}
