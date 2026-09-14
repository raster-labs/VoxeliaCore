// SPDX-License-Identifier: MIT

import Testing
import VoxeliaImaging
@testable import VoxeliaSpatial

@Suite("Exact geometric boundary predicates")
struct ExactWorldBoundaryTests {
  @Test("Rational elimination independently classifies represented oblique and reflected world points")
  func independentWorldCorpus() throws {
    #expect(WorldBoundaryReferenceVectors.cases.count == 288)
    var sampledCases = 0
    for (caseIndex, reference) in WorldBoundaryReferenceVectors.cases.enumerated() {
      let values = reference.bits.map(Double.init(bitPattern:))
      let origin = try FinitePoint3D(x: values[0], y: values[1], z: values[2])
      let x = try UnitVector3D(x: values[3], y: values[4], z: values[5])
      let y = try UnitVector3D(x: values[6], y: values[7], z: values[8])
      let z = try UnitVector3D(x: values[9], y: values[10], z: values[11])
      let point = try FinitePoint3D(x: values[15], y: values[16], z: values[17])
      let frame = try CartesianFrame3D(origin: origin, xAxis: x, yAxis: y, zAxis: z)
      let order = CartesianFrameCoordinateOrder(frame: frame)
      for (axisIndex, axis) in [FrameCoordinateAxis.x, .y, .z].enumerated() {
        var query = order.coordinate(of: point, axis: axis)
        for boundary in -1..<4 {
          #expect(query.compareToHalfInteger(after: boundary, scale: values[12 + axisIndex])
            == reference.orders[axisIndex * 5 + boundary + 1], "vector \(caseIndex), axis \(axisIndex), boundary \(boundary)")
        }
      }
      // All 288 cases exercise Spatial order. The 216 moderate-origin cases
      // also exercise Imaging. Its existing translated affine constructor
      // can refuse huge oblique origins before a sampler can be constructed;
      // this increment does not relax that independent admission contract.
      if abs(origin.x) > 1_000_000 { continue }
      let original = try PH03Fixture.volume(dimensions: (4, 4, 4), values: Array(0..<64))
      let geometry = try VoxelCenterGeometry(dimensions: original.layout.dimensions,
        origin: origin, xDirection: x, yDirection: y, zDirection: z,
        spacing: .init(x: values[12], y: values[13], z: values[14]))
      let volume = try NativeScalarVolume(storage: original.storage, layout: original.layout,
        byteOrder: original.byteOrder, significantBits: original.significantBits,
        calibration: original.calibration, polarity: original.polarity, geometry: geometry,
        sourceIdentity: original.sourceIdentity)
      let sampler = try ScalarVolumeSampler(volume: volume)
      let selected = sampler.nearestVoxelIndices(atWorldPoint: point)
      #expect([selected.x ?? -1, selected.y ?? -1, selected.z ?? -1] == reference.indices,
        "vector \(caseIndex)")
      let expected: Double? = reference.indices.contains(-1) ? nil
        : Double(reference.indices[0] + 4 * reference.indices[1] + 16 * reference.indices[2])
      #expect(try sampler.sample(atWorldPoint: point, interpolation: .nearest, values: .stored)?.value == expected,
        "vector \(caseIndex)")
      sampledCases += 1
    }
    #expect(sampledCases == 216)
  }

  @Test("Dyadic arithmetic preserves cancellation, wide carry and underflow signs")
  func arithmeticExtremes() {
    let large = ExactBinary(Double.greatestFiniteMagnitude)
    let tiny = ExactBinary(Double.leastNonzeroMagnitude)
    #expect(((large + tiny) - large - tiny).sign == 0)
    #expect(((large - tiny) - large).sign == -1)
    #expect(((large + tiny) * (large - tiny) - large * large + tiny * tiny).sign == 0)
    #expect((tiny * tiny).sign == 1)
    #expect((-tiny * tiny).sign == -1)
    let one = ExactBinary(1)
    let two64 = ExactBinary(Double(sign: .plus, exponent: 64, significand: 1))
    let limb = two64 - one
    let two = ExactBinary(2)
    #expect((limb * limb - (two64 * two64 - two * two64 + one)).sign == 0)
    let cube = limb * limb * limb
    let three = ExactBinary(3)
    #expect((cube - (two64 * two64 * two64 - three * two64 * two64 + three * two64 - one)).sign == 0)
    #expect((ExactBinary(Int.min) + ExactBinary(Int.max) + one).sign == 0)
    for exponent in [-1074, -1022, -129, -128, -127, -65, -64, -63, 0, 63, 64, 127, 128, 129, 1023] {
      let value = ExactBinary(Double(sign: .plus, exponent: exponent, significand: 1))
      #expect(((value + tiny) - tiny - value).sign == 0)
      #expect(((value + one) * (value - one) - value * value + one).sign == 0)
    }
  }

  @Test("Uncertain rounded intervals defer to exact arithmetic")
  func intervalCertificates() {
    let max = OutwardInterval(Double.greatestFiniteMagnitude)
    let tiny = OutwardInterval(Double.leastNonzeroMagnitude)
    #expect((max * max).certifiedSign == 1)
    #expect((tiny * tiny).certifiedSign == nil)
    #expect(((max + tiny) - max).certifiedSign == nil)
    let midpoint = 0.5
    #expect((OutwardInterval(midpoint.nextDown) + OutwardInterval(1) - OutwardInterval(1.5)).certifiedSign == nil)
    #expect((OutwardInterval(3) - OutwardInterval(1)).certifiedSign == 1)
    #expect((OutwardInterval(-3) + OutwardInterval(1)).certifiedSign == -1)
    #expect((OutwardInterval(3) - OutwardInterval(3)).certifiedSign == 0)
    for integer in [Int.min, -(1 << 53) - 1, -(1 << 52), -1, 0, 1 << 52, (1 << 53) + 1, Int.max] {
      let interval = OutwardInterval.halfInteger(after: integer)
      let exact = ExactBinary(integer) + .half
      #expect((exact - ExactBinary(interval.lower)).sign >= 0)
      #expect((exact - ExactBinary(interval.upper)).sign <= 0)
    }
  }

  @Test("World order remains defined when ordinary subtraction or multiplication overflows")
  func extremeFrameQueries() throws {
    let largest = Double.greatestFiniteMagnitude
    let frame = try CartesianFrame3D(origin: .init(x: -largest, y: 0, z: 0),
      xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
    let order = CartesianFrameCoordinateOrder(frame: frame)
    var query = order.coordinate(of: try .init(x: largest, y: 0, z: 0), axis: .x)
    #expect(query.compareToHalfInteger(after: 1, scale: largest) == 1)
    #expect(query.compareToHalfInteger(after: 2, scale: largest) == -1)
    #expect(query.compareToHalfInteger(after: Int.max, scale: largest) == -1)
    #expect(query.compareToHalfInteger(after: Int.min, scale: largest) == 1)
    let tiny = Double.leastNonzeroMagnitude
    var subnormal = order.coordinate(of: try .init(x: -largest, y: tiny, z: 0), axis: .y)
    #expect(subnormal.compareToHalfInteger(after: 0, scale: tiny) == 1)
    #expect(subnormal.compareToHalfInteger(after: 1, scale: tiny) == -1)
  }
}
