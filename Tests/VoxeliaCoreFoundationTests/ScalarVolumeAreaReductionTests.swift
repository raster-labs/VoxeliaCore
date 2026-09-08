// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Generic scalar volume area reduction")
struct ScalarVolumeAreaReductionTests {
    @Test("fractional ratios on every axis match an independent subdivided-cell oracle")
    func subdividedCellOracle() throws {
        let dimensions = try VolumeDimensions(x: 5, y: 7, z: 11)
        let values = (0..<dimensions.voxelCount).map { UInt8(($0 * 73 + 19) % 251) }
        let source = try PH03Fixture.volume(dimensions: dimensions, values: values)
        for axis in [VolumeAxis.x, .y, .z] {
            let count = axis == .x ? dimensions.x : axis == .y ? dimensions.y : dimensions.z
            for target in [1, count / 2, count - 1, count] {
                let reduced = try ScalarVolumeAreaReduction.reduce(
                    source, along: axis, to: target, maximumByteCount: values.count)
                let size = reduced.layout.dimensions
                for z in 0..<size.z { for y in 0..<size.y { for x in 0..<size.x {
                    // Independent oracle: subdivide every source cell into
                    // target identical unit cells, then take contiguous groups.
                    var units = [UInt8]()
                    for position in 0..<count {
                        let sx = axis == .x ? position : x
                        let sy = axis == .y ? position : y
                        let sz = axis == .z ? position : z
                        let value = values[sx + dimensions.x * (sy + dimensions.y * sz)]
                        units.append(contentsOf: repeatElement(value, count: target))
                    }
                    let outputIndex = axis == .x ? x : axis == .y ? y : z
                    let selected = units[(outputIndex * count)..<((outputIndex + 1) * count)]
                    let mean = Double(selected.reduce(0) { $0 + Int($1) }) / Double(count)
                    #expect(try reduced.storedInteger(x: x, y: y, z: z) == Int64(mean.rounded()))
                } } }
                #expect(reduced.layout.encoding == source.layout.encoding)
                #expect(reduced.calibration == source.calibration)
                #expect(reduced.polarity == source.polarity)
            }
        }
        #expect(try (0..<values.count).map { try source.storage.byte(at: $0) } == values)
    }

    @Test("a five-cell ramp reduced to three keeps rational means and world support")
    func geometryAndProvenance() throws {
        let dimensions = try VolumeDimensions(x: 1, y: 1, z: 5)
        let source = try PH03Fixture.volume(
            dimensions: dimensions, values: [0, 10, 20, 30, 40],
            origin: FinitePoint3D(x: 10, y: 20, z: 30),
            spacing: VoxelSpacing3D(x: 0.3, y: 0.7, z: 2))
        let reduced = try ScalarVolumeAreaReduction.reduce(
            source, along: .z, to: 3, maximumByteCount: 3)
        #expect(try (0..<3).map { try reduced.storedInteger(x: 0, y: 0, z: $0) } == [4, 20, 36])
        #expect(abs(reduced.geometry.spacing.z - 10.0 / 3.0) < 1e-12)
        #expect(abs(reduced.geometry.frame.origin.z - (30 + 2.0 / 3.0)) < 1e-12)
        let lower = reduced.geometry.frame.origin.z - reduced.geometry.spacing.z / 2
        let upper = lower + 3 * reduced.geometry.spacing.z
        #expect(abs(lower - 29) < 1e-12)
        #expect(abs(upper - 39) < 1e-12)
        #expect(reduced.geometry.frame.handedness == source.geometry.frame.handedness)
        #expect(reduced.sourceIdentity != source.sourceIdentity)
        let again = try ScalarVolumeAreaReduction.reduce(
            source, along: .z, to: 3, maximumByteCount: 100)
        #expect(again.sourceIdentity == reduced.sourceIdentity)
        #expect(again.contentIdentity == reduced.contentIdentity)
        let identity = try ScalarVolumeAreaReduction.reduce(
            source, along: .z, to: 5, maximumByteCount: 0)
        #expect(identity == source)
    }

    @Test("half covered output remains included; less than half is excluded")
    func exclusionCoverage() throws {
        let exclusion = try ScalarStoredValueExclusion(inclusiveLowerBound: 250, upperBound: 255)
        let source = try PH03Fixture.volume(
            dimensions: (6, 1, 1), values: [10, 250, 250, 250, 30, 50],
            storedValueExclusion: exclusion)
        let reduced = try ScalarVolumeAreaReduction.reduce(
            source, along: .x, to: 3, maximumByteCount: 3)
        #expect(try reduced.storedInteger(x: 0, y: 0, z: 0) == 10)
        #expect(try reduced.storedInteger(x: 1, y: 0, z: 0) == 250)
        #expect(try reduced.storedInteger(x: 2, y: 0, z: 0) == 40)
        #expect(reduced.storedValueExclusion == exclusion)
        let sparse = try ScalarVolumeAreaReduction.reduce(
            source, along: .x, to: 2, maximumByteCount: 2)
        #expect(try sparse.storedInteger(x: 0, y: 0, z: 0) == 250)
        #expect(try sparse.storedInteger(x: 1, y: 0, z: 0) == 40)
    }

    @Test("a valid mean cannot silently alias the excluded interval")
    func exclusionAliasRefuses() throws {
        let source = try PH03Fixture.volume(
            dimensions: (2, 1, 1), values: [0, 20],
            storedValueExclusion: ScalarStoredValueExclusion(inclusiveLowerBound: 10, upperBound: 10))
        #expect(throws: ImagingContractError.areaReductionIncludedMeanExcluded) {
            try ScalarVolumeAreaReduction.reduce(source, along: .x, to: 1, maximumByteCount: 1)
        }
    }

    @Test("signed and unsigned layouts, shifted significant bits and byte order remain exact")
    func nativeRepresentations() throws {
        for encoding in NativeScalarEncoding.allCases {
            for order in [VoxelByteOrder.littleEndian, .bigEndian] {
                let allocated = encoding.allocatedBits
                let stored = allocated == 16 ? 12 : 6
                let high = allocated - 2
                let input: [Int64] = encoding.isSigned ? [-13, -12, 7, 8] : [0, 1, 30, 31]
                let source = try makeVolume(
                    input, encoding: encoding, order: order, bits: stored, high: high)
                let reduced = try ScalarVolumeAreaReduction.reduce(
                    source, along: .x, to: 2, maximumByteCount: 4)
                let expected: [Int64] = encoding.isSigned ? [-13, 8] : [1, 31]
                #expect(try (0..<2).map { try reduced.storedInteger(x: $0, y: 0, z: 0) } == expected)
                #expect(reduced.byteOrder == order)
                #expect(reduced.significantBits == source.significantBits)
                #expect(reduced.calibration == source.calibration)
                #expect(reduced.polarity == source.polarity)
                #expect(try reduced.calibratedValue(x: 0, y: 0, z: 0)
                    == Double(expected[0]) * -2 + 17)
            }
        }
    }

    @Test("invalid axes, upsampling, budgets and label images are refused before execution")
    func refusals() throws {
        let source = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [0, 1, 2])
        #expect(throws: ImagingContractError.invalidAreaReductionAxis) {
            try ScalarVolumeAreaReduction.reduce(source, along: .component, to: 1, maximumByteCount: 10)
        }
        for count in [-1, 0, 4] {
            #expect(throws: ImagingContractError.invalidAreaReductionExtent(source: 3, requested: count)) {
                try ScalarVolumeAreaReduction.reduce(source, along: .x, to: count, maximumByteCount: 10)
            }
        }
        #expect(throws: ImagingContractError.reductionBudgetExceeded(required: 2, maximum: 1)) {
            try ScalarVolumeAreaReduction.reduce(source, along: .x, to: 2, maximumByteCount: 1)
        }
        #expect(throws: ImagingContractError.reductionBudgetExceeded(required: 0, maximum: -1)) {
            try ScalarVolumeAreaReduction.reduce(source, along: .x, to: 2, maximumByteCount: -1)
        }
        let labels = try PH03Fixture.volume(
            dimensions: (2, 1, 1), values: [1, 2], interpretation: .label)
        #expect(throws: ImagingContractError.unsupportedReductionLayout) {
            try ScalarVolumeAreaReduction.reduce(labels, along: .x, to: 1, maximumByteCount: 10)
        }
        #expect(ImagingRefusalRegistry.identity(for: .areaReductionIncludedMeanExcluded).code == "VOX-IMG-025")
    }

    @Test("cancelled work does not return an identity result or a partial output")
    func cancellation() async throws {
        let source = try PH03Fixture.volume(dimensions: (3, 1, 1), values: [10, 20, 30])
        for count in [1, 3] {
            let outcome = await Task {
                unsafe withUnsafeCurrentTask { unsafe $0?.cancel() }
                do {
                    _ = try ScalarVolumeAreaReduction.reduce(
                        source, along: .x, to: count, maximumByteCount: 100)
                    return false
                } catch is CancellationError {
                    return true
                } catch {
                    return false
                }
            }.value
            #expect(outcome)
        }
    }

    private func makeVolume(
        _ values: [Int64], encoding: NativeScalarEncoding,
        order: VoxelByteOrder, bits: Int, high: Int
    ) throws -> NativeScalarVolume {
        var bytes = [UInt8]()
        for value in values {
            let pattern = (UInt16(truncatingIfNeeded: value) & UInt16((1 << bits) - 1))
                << (high + 1 - bits)
            if encoding.bytesPerComponent == 1 {
                bytes.append(UInt8(truncatingIfNeeded: pattern))
            } else {
                let pair = [UInt8(truncatingIfNeeded: pattern), UInt8(truncatingIfNeeded: pattern >> 8)]
                bytes.append(contentsOf: order == .littleEndian ? pair : Array(pair.reversed()))
            }
        }
        let dimensions = try VolumeDimensions(x: values.count, y: 1, z: 1)
        return try NativeScalarVolume(
            storage: ImmutableByteStorage(copying: bytes, budget: ByteStorageBudget(maximumBytes: bytes.count)),
            layout: ContiguousVolumeLayout(dimensions: dimensions, encoding: encoding, components: [.scalar]),
            byteOrder: order,
            significantBits: SignificantBitLayout(bitsStored: bits, highBit: high, allocatedBits: encoding.allocatedBits),
            calibration: LinearCalibration(slope: -2, intercept: 17),
            polarity: .lowValuesBright,
            geometry: VoxelCenterGeometry(
                dimensions: dimensions,
                origin: FinitePoint3D(x: 1, y: 2, z: 3),
                xDirection: UnitVector3D(x: 0, y: 1, z: 0),
                yDirection: UnitVector3D(x: -1, y: 0, z: 0),
                zDirection: UnitVector3D(x: 0, y: 0, z: 1),
                spacing: VoxelSpacing3D(x: 0.5, y: 1.5, z: 2.5),
                requiring: .rightHanded),
            sourceIdentity: VoxeliaOpaqueIdentity(
                domain: VoxeliaDigestDomain("voxelia.validation.area-reduction.v1"), canonicalPayload: bytes)
        )
    }
}
