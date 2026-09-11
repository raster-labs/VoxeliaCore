// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Nearest selection at world-space boundaries")
struct ScalarWorldNearestBoundaryTests {
  @Test("Closed world support retains only points on or inside each outer boundary", arguments: [0, 1, 2])
  func worldSupport(axis: Int) throws {
    let volume = try PH03Fixture.volume(
      dimensions: .init(x: axis == 0 ? 2 : 1, y: axis == 1 ? 2 : 1, z: axis == 2 ? 2 : 1),
      values: [0, 255],
      origin: .init(x: axis == 0 ? -1 : 0, y: axis == 1 ? -1 : 0, z: axis == 2 ? -1 : 0),
      spacing: .init(x: axis == 0 ? 3 : 1, y: axis == 1 ? 3 : 1, z: axis == 2 ? 3 : 1))
    let sampler = try ScalarVolumeSampler(volume: volume)
    // Centres -1 and 2, with spacing 3, give exact support [-2.5, 3.5].
    for boundary in [-2.5, 3.5] {
      for coordinate in [boundary.nextDown, boundary, boundary.nextUp] {
        let point = try FinitePoint3D(x: axis == 0 ? coordinate : 0,
          y: axis == 1 ? coordinate : 0, z: axis == 2 ? coordinate : 0)
        let expected: Double? = coordinate < -2.5 || coordinate > 3.5 ? nil
          : (coordinate < 0.5 ? 0 : 255)
        let result = try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .stored)
        #expect(result?.value == expected)
        #expect(result?.coverage == (expected == nil ? nil : 1))
      }
    }
  }

  @Test("Boundary selection precedes source exclusion, calibration and replacement pipelines")
  func sourceValues() throws {
    let source = try PH03Fixture.volume(dimensions: .init(x: 2, y: 1, z: 1), values: [0, 2],
      origin: .init(x: -1, y: 0, z: 0), spacing: .init(x: 3, y: 1, z: 1))
    let volume = try NativeScalarVolume(storage: source.storage, layout: source.layout,
      byteOrder: source.byteOrder, significantBits: source.significantBits,
      calibration: .init(slope: -2, intercept: 7), polarity: .lowValuesBright,
      geometry: source.geometry, sourceIdentity: source.sourceIdentity)
    let sampler = try ScalarVolumeSampler(volume: volume)
    let domain = try ScalarValueDomainDescriptor(identity: .init(opaqueIdentity: source.sourceIdentity),
      unit: nil, provenance: nil)
    let pipeline = try ScalarValuePipeline(inputDomain: domain, outputDomain: domain,
      transform: .lookupTable(.init(inputOrigin: 0, inputStep: 1, values: [0, 1, 4], interpolation: .linear)))
    let excludedPipeline = try ScalarValuePipeline(inputDomain: domain, outputDomain: domain,
      transform: .lookupTable(.init(inputOrigin: 0, inputStep: 1, values: [0, 1, 4], interpolation: .linear)),
      storedValueExclusion: .init(inclusiveLowerBound: 2, upperBound: 2))
    let excludedSource = try PH03Fixture.volume(dimensions: source.layout.dimensions, values: [0, 2],
      origin: source.geometry.frame.origin, spacing: source.geometry.spacing,
      storedValueExclusion: .init(inclusiveLowerBound: 0, upperBound: 0))
    let excludedSampler = try ScalarVolumeSampler(volume: excludedSource)
    let midpoint = 0.5
    for coordinate in [midpoint.nextDown, midpoint, midpoint.nextUp] {
      let point = try FinitePoint3D(x: coordinate, y: 0, z: 0)
      let lower = coordinate < midpoint
      #expect(try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .stored)?.value == (lower ? 0 : 2))
      #expect(try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .calibrated)?.value == (lower ? 7 : 3))
      #expect(try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .pipeline(pipeline))?.value == (lower ? 0 : 4))
      #expect(try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .pipeline(excludedPipeline))?.value == (lower ? 0 : nil))
      #expect(try excludedSampler.sample(atWorldPoint: point, interpolation: .nearest, values: .stored)?.value == (lower ? nil : 2))
    }
  }

  @Test("The representable point below a world midpoint stays in the lower voxel", arguments: [0, 1, 2])
  func worldMidpoint(axis: Int) throws {
    let volume = try PH03Fixture.volume(
      dimensions: .init(x: axis == 0 ? 2 : 1, y: axis == 1 ? 2 : 1, z: axis == 2 ? 2 : 1),
      values: [0, 255],
      origin: .init(x: axis == 0 ? -1 : 0, y: axis == 1 ? -1 : 0, z: axis == 2 ? -1 : 0),
      spacing: .init(x: axis == 0 ? 3 : 1, y: axis == 1 ? 3 : 1, z: axis == 2 ? 3 : 1))
    let sampler = try ScalarVolumeSampler(volume: volume)
    // The exact voxel centres are -1 and 2, hence their exact world midpoint
    // is 0.5. No inverse, division, sampling API or patient input defines this
    // expectation. A rounded intermediate index must not turn nextDown into
    // an exact tie and choose the other source value.
    let midpoint = 0.5
    for coordinate in [midpoint.nextDown, midpoint, midpoint.nextUp] {
      let point = try FinitePoint3D(x: axis == 0 ? coordinate : 0,
        y: axis == 1 ? coordinate : 0, z: axis == 2 ? coordinate : 0)
      let result = try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .stored)
      #expect(result?.value == (coordinate < 0.5 ? 0 : 255))
    }
  }
}
