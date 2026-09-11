// SPDX-License-Identifier: MIT

import Testing
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Scalar world-coordinate precision")
struct ScalarWorldCoordinatePrecisionTests {
  @Test("World sampling retains local coordinates under translated non-binary spacing", arguments: [0, 1, 2])
  func translatedIndex(axis: Int) throws {
    for translation in [-300.125, 300.125, -1_099_511_627_776.125, 1_099_511_627_776.125] {
      let dimensions = try VolumeDimensions(x: axis == 0 ? 1024 : 3,
        y: axis == 1 ? 1024 : 3, z: axis == 2 ? 1024 : 3)
      let stride = axis == 0 ? 1 : (axis == 1 ? dimensions.x : dimensions.x * dimensions.y)
      let volume = try PH03Fixture.volume(dimensions: dimensions,
        values: (0..<(1024 * 9)).map { ($0 / stride) % 2 == 0 ? 0 : 255 },
        origin: .init(x: axis == 0 ? translation : 8, y: axis == 1 ? translation : 16,
          z: axis == 2 ? translation : 32),
        spacing: .init(x: axis == 0 ? 0.75 : 0.5, y: axis == 1 ? 0.75 : 0.5,
          z: axis == 2 ? 0.75 : 0.5))
      let sampler = try ScalarVolumeSampler(volume: volume)
      let projection = try VoxelCoordinateProjection(geometry: volume.geometry)
      var coordinateErrors = 0
      var selectionErrors = 0
      var projectionErrors = 0
      for column in 0..<192 {
        // All world operands are exactly represented dyadic rationals. The
        // exact source coordinate is (13 + 32 * column) / 6, independently of
        // translation, inverse-matrix computation or either sampling API.
        let world = translation + 1.625 + Double(column) * 4
        let point = try FinitePoint3D(x: axis == 0 ? world : 8.5,
          y: axis == 1 ? world : 16.5, z: axis == 2 ? world : 32.5)
        let numerator = 13 + 32 * column
        let expectedIndex = Double(numerator) / 6
        let nearest = (2 * numerator + 6) / 12
        let expectedValue = nearest % 2 == 0 ? 0.0 : 255.0
        let index = try sampler.voxelIndex(ofWorldPoint: point)
        let projected = try projection.indexPosition(of: point)
        let coordinate = axis == 0 ? index.x : (axis == 1 ? index.y : index.z)
        let reference = axis == 0 ? projected.x : (axis == 1 ? projected.y : projected.z)
        coordinateErrors += coordinate == expectedIndex ? 0 : 1
        projectionErrors += reference == expectedIndex ? 0 : 1
        let sample = try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .stored)
        selectionErrors += sample?.value == expectedValue ? 0 : 1
      }
      #expect(projectionErrors == 0)
      #expect(coordinateErrors == 0, "axis \(axis), translation \(translation), incorrect coordinates \(coordinateErrors)")
      #expect(selectionErrors == 0, "axis \(axis), translation \(translation), incorrect nearest selections \(selectionErrors)")
    }
  }

  @Test("Closed world-space support distinguishes adjacent represented points", arguments: [0, 1, 2])
  func support(axis: Int) throws {
    for translation in [-300.125, 300.125, -1_099_511_627_776.125, 1_099_511_627_776.125] {
      let dimensions = try VolumeDimensions(x: axis == 0 ? 4 : 1,
        y: axis == 1 ? 4 : 1, z: axis == 2 ? 4 : 1)
      let volume = try PH03Fixture.volume(dimensions: dimensions, values: [255, 255, 255, 255],
        origin: .init(x: axis == 0 ? translation : 0, y: axis == 1 ? translation : 0,
          z: axis == 2 ? translation : 0),
        spacing: .init(x: 0.75, y: 0.75, z: 0.75))
      let sampler = try ScalarVolumeSampler(volume: volume)
      for boundary in [translation - 0.375, translation + 2.625] {
        for coordinate in [boundary.nextDown, boundary, boundary.nextUp] {
          let point = try FinitePoint3D(x: axis == 0 ? coordinate : 0,
            y: axis == 1 ? coordinate : 0, z: axis == 2 ? coordinate : 0)
          let expected = coordinate >= translation - 0.375 && coordinate <= translation + 2.625
          let sample = try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .stored)
          #expect((sample != nil) == expected)
        }
      }
    }
  }
}
