// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("Tests require an Apple operating system.")
#endif
#if !arch(arm64)
    #error("Tests require ARM64.")
#endif

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial
import VoxeliaStorage

@Suite("Categorical fields and independent binary masks")
struct CategoricalImagingTests {
    @Test("unsigned label widths and byte orders preserve full integer identifiers")
    func nativeLabels() throws {
        for encoding in [NativeScalarEncoding.unsignedInteger8, .unsignedInteger16, .unsignedInteger32] {
            let maximum: UInt32 = encoding == .unsignedInteger8 ? 255 : encoding == .unsignedInteger16 ? 65535 : .max
            let expected: [UInt32] = [0, 17, maximum, 17]
            for order in [VoxelByteOrder.littleEndian, .bigEndian] {
                let volume = try field(expected, encoding: encoding, order: order)
                #expect(try volume.label(x: 0, y: 0, z: 0) == 0)
                #expect(try volume.label(x: 1, y: 0, z: 0) == 17)
                #expect(try volume.label(x: 0, y: 1, z: 0) == maximum)
                let counts = try volume.labelCounts(maximumDistinctLabels: 3)
                #expect(counts.map(\.identifier) == [0, 17, maximum])
                #expect(counts.map(\.voxelCount) == [1, 2, 1])
                #expect(throws: ImagingContractError.categoricalSelectionLimitExceeded) {
                    try volume.labelCounts(maximumDistinctLabels: 2)
                }
                #expect(throws: (any Error).self) { try volume.label(x: Int.max, y: 0, z: 0) }
            }
        }
    }

    @Test("layout admission separates categorical labels from scalar reconstruction")
    func layoutRefusal() throws {
        let volume = try field([0, 17, 16_777_217, .max])
        for encoding in [NativeScalarEncoding.signedInteger8, .signedInteger16, .signedInteger32] {
            let invalid = try ContiguousVolumeLayout(dimensions: volume.layout.dimensions, encoding: encoding,
                components: [.init(interpretation: .label)])
            #expect(throws: ImagingContractError.invalidCategoricalLayout) {
                try CategoricalLabelVolume(storage: volume.storage, layout: invalid, byteOrder: .littleEndian,
                    geometry: volume.geometry, sourceIdentity: volume.sourceIdentity)
            }
        }
        for components in [[VolumeComponentMetadata.scalar], [.init(interpretation: .label), .init(interpretation: .label)]] {
            let invalid = try ContiguousVolumeLayout(dimensions: volume.layout.dimensions,
                                                     encoding: .unsignedInteger32, components: components)
            #expect(throws: ImagingContractError.invalidCategoricalLayout) {
                try CategoricalLabelVolume(storage: volume.storage, layout: invalid, byteOrder: .littleEndian,
                    geometry: volume.geometry, sourceIdentity: volume.sourceIdentity)
            }
        }
        let scalar = try NativeScalarVolume(storage: volume.storage, layout: volume.layout,
            byteOrder: volume.byteOrder, significantBits: .fullWidth(for: .unsignedInteger32), calibration: .identity,
            polarity: .lowValuesDark, geometry: volume.geometry, sourceIdentity: volume.sourceIdentity)
        #expect(throws: ImagingContractError.samplingComponentInterpretationUnsupported) {
            try ScalarVolumeSampler(volume: scalar)
        }
        let empty = try ImmutableByteStorage(adopting: [], budget: .init(maximumBytes: 0))
        #expect(throws: ImagingContractError.storageByteCountMismatch(expected: 16, actual: 0)) {
            try CategoricalLabelVolume(storage: empty, layout: volume.layout, byteOrder: volume.byteOrder,
                geometry: volume.geometry, sourceIdentity: volume.sourceIdentity)
        }
    }

    @Test("nearest labels use half-open support and increasing-index ties without float conversion")
    func nearestSupport() throws {
        let volume = try field([0, 16_777_217, 9, .max])
        let sampler = try CategoricalVolumeSampler(volume: volume)
        for (x, expected) in [(-0.5, UInt32(0)), (0.5.nextDown, 0), (0.5, 16_777_217),
                              (1.5.nextDown, 16_777_217)] {
            #expect(try sampler.label(atWorldPoint: .init(x: x, y: 0, z: 0)) == expected)
        }
        for point in [(-0.5.nextUp, 0.0, 0.0), (1.5, 0, 0), (0, 1.5, 0), (0, 0, 0.5)] {
            #expect(try sampler.label(atWorldPoint: .init(x: point.0, y: point.1, z: point.2)) == nil)
        }
        #expect(try sampler.label(atWorldPoint: .init(x: 1, y: 1, z: 0)) == UInt32.max)
        let shifted = try geometry(origin: .init(x: 1024, y: -64, z: 256), reflected: true,
                                   spacing: .init(x: 2, y: 4, z: 8))
        let rotated = try CategoricalVolumeSampler(volume: field([7, 8, 9, 10], geometry: shifted))
        // Reflected axes: x advances world Y by 2, y advances world X by 4.
        #expect(try rotated.label(atWorldPoint: .init(x: 1028, y: -62, z: 256)) == 10)
        #expect(try rotated.label(atWorldPoint: .init(x: 1024, y: -63, z: 256)) == 8)
    }

    @Test("mask algebra preserves overlap and refuses same-count foreign geometry")
    func binaryAlgebra() throws {
        let left = try mask([1, 1, 0, 0])
        let right = try mask([0, 1, 1, 0])
        let budget = try ByteStorageBudget(maximumBytes: 1)
        for (operation, expected) in [(BinaryMaskOperation.union, [1, 1, 1, 0]),
            (.intersection, [0, 1, 0, 0]), (.subtract, [1, 0, 0, 0]), (.exclusiveOr, [1, 0, 1, 0])] {
            let result = try left.combining(right, operation: operation, budget: budget)
            #expect(try bytes(result) == expected.map(UInt8.init))
            #expect(result.selectedVoxelCount == expected.reduce(0, +))
            #expect(result.geometry == left.geometry)
            #expect(result.fieldIdentity != left.fieldIdentity)
        }
        #expect(try bytes(left.inverted(budget: budget)) == [0, 0, 1, 1])
        #expect(try bytes(left) == [1, 1, 0, 0] && bytes(right) == [0, 1, 1, 0])
        for alternate in [try geometry(origin: .init(x: 1, y: 0, z: 0)),
                          try geometry(reflected: true), try geometry(spacing: .init(x: 2, y: 1, z: 1)),
                          try geometry(dimensions: .init(x: 4, y: 1, z: 1))] {
            let other = try mask([0, 1, 1, 0], geometry: alternate)
            #expect(throws: ImagingContractError.maskGeometryMismatch) {
                try left.combining(other, operation: .union, budget: budget)
            }
        }
        #expect(throws: ImagingContractError.invalidBinaryMaskPadding) {
            try BinaryVoxelMask(packedBits: .init(adopting: [0x80], budget: .init(maximumBytes: 1)),
                                geometry: geometry(), sourceIdentity: identity(1))
        }
        #expect(try mask([0, 0, 0, 0]).selectedVoxelCount == 0)
        #expect(throws: StorageContractError.budgetExceeded(requested: 1, maximum: 0)) {
            try left.combining(right, operation: .union, budget: .init(maximumBytes: 0))
        }
    }

    @Test("label-derived masks have bounded exact selection and source-bound identities")
    func selectionAndIdentity() throws {
        let source = try field([0, 1, 1, 9])
        let sameBytes = try field([0, 1, 1, 9], sourceTag: 2)
        #expect(source.contentIdentity == sameBytes.contentIdentity)
        #expect(source.fieldIdentity != sameBytes.fieldIdentity)
        let selected = try BinaryVoxelMask.selecting([0, 9], from: source,
            maximumSelectedLabels: 2, budget: .init(maximumBytes: 4))
        #expect(try bytes(selected) == [1, 0, 0, 1])
        #expect(try BinaryVoxelMask.selecting([], from: source, maximumSelectedLabels: 0,
            budget: .init(maximumBytes: 4)).selectedVoxelCount == 0)
        #expect(throws: ImagingContractError.categoricalSelectionLimitExceeded) {
            try BinaryVoxelMask.selecting([0, 9], from: source, maximumSelectedLabels: 1,
                budget: .init(maximumBytes: 4))
        }
        var input: [UInt8] = [0, 1, 1, 0]
        let original = try mask(input)
        input[0] = 1
        #expect(try bytes(original) == [0, 1, 1, 0])
        #expect(try field([0, 1, 1, 9], geometry: geometry(reflected: true)).contentIdentity != source.contentIdentity)
    }

    @Test("explicit plane sampling preserves nil versus zero and checks payload and work before output")
    func planeEvaluation() throws {
        let source = try field([0, 17, 9, 8])
        let frame = try CartesianFrame3D(origin: .init(x: -0.5, y: 0, z: 0),
            xAxis: .init(x: 1, y: 0, z: 0), yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1))
        let grid = try ScalarSamplingGrid(frame: frame, columns: 5, rows: 1, columnSpacing: 0.5, rowSpacing: 1)
        let request = try CategoricalPlaneSamplingRequest(field: source, grid: grid)
        let count = 5 * MemoryLayout<UInt32?>.stride
        let result = try CategoricalPlaneSampling.evaluate(request, budget: .init(maximumBytes: count), maximumSampleCount: 5)
        #expect(result.labels == [0, 0, 17, 17, nil])
        #expect(result.outputPayloadBytes == count && result.sourceFieldIdentity == source.fieldIdentity)
        #expect(result.requestIdentity == request.contentIdentity)
        let repeatResult = try CategoricalPlaneSampling.evaluate(request, budget: .init(maximumBytes: count), maximumSampleCount: 5)
        #expect(repeatResult.contentIdentity == result.contentIdentity)
        #expect(throws: StorageContractError.budgetExceeded(requested: count, maximum: count - 1)) {
            try CategoricalPlaneSampling.evaluate(request, budget: .init(maximumBytes: count - 1), maximumSampleCount: 5)
        }
        #expect(throws: ImagingContractError.samplingBudgetExceeded(field: .sampleCount, required: 5, maximum: 4)) {
            try CategoricalPlaneSampling.evaluate(request, budget: .init(maximumBytes: count), maximumSampleCount: 4)
        }
        #expect(throws: (any Error).self) { try CategoricalPlaneSamplingRequest(field: source, grid: grid, depthOffset: .infinity) }
    }

    @Test("cancelled mask work produces no result and leaves its source untouched")
    func cancellation() async throws {
        let source = try mask([1, 0, 1, 0])
        let operation = Task {
            unsafe withUnsafeCurrentTask { unsafe $0?.cancel() }
            return try source.inverted(budget: .init(maximumBytes: 4))
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(try bytes(source) == [1, 0, 1, 0])
    }

    @Test("partial final bytes preserve padding, membership and packed allocation bounds")
    func packedMask() throws {
        let grid = try geometry(dimensions: .init(x: 3, y: 3, z: 1))
        let storage = try ImmutableByteStorage(adopting: [1, 1], budget: .init(maximumBytes: 2))
        let source = try BinaryVoxelMask(packedBits: storage, geometry: grid, sourceIdentity: identity(1))
        #expect(source.storage.count == 2 && source.selectedVoxelCount == 2)
        #expect(try source.contains(x: 0, y: 0, z: 0) && source.contains(x: 2, y: 2, z: 0))
        let sampler = try BinaryVoxelMaskSampler(mask: source)
        #expect(try sampler.contains(atWorldPoint: .init(x: 0, y: 0, z: 0)) == true)
        #expect(try sampler.contains(atWorldPoint: .init(x: 0.5, y: 0, z: 0)) == false)
        #expect(try sampler.contains(atWorldPoint: .init(x: 2.5, y: 0, z: 0)) == nil)
        let inverted = try source.inverted(budget: .init(maximumBytes: 2))
        #expect(inverted.selectedVoxelCount == 7)
        #expect(try inverted.storage.byte(at: 0) == 254 && inverted.storage.byte(at: 1) == 0)
        #expect(throws: StorageContractError.budgetExceeded(requested: 2, maximum: 1)) {
            try source.inverted(budget: .init(maximumBytes: 1))
        }
        #expect(throws: ImagingContractError.invalidBinaryMaskPadding) {
            try BinaryVoxelMask(packedBits: .init(adopting: [1, 2], budget: .init(maximumBytes: 2)),
                                geometry: grid, sourceIdentity: identity(1))
        }
    }

    private func bytes(_ mask: BinaryVoxelMask) throws -> [UInt8] {
        let size = mask.geometry.dimensions
        return try (0..<size.voxelCount).map { index in
            try mask.contains(x: index % size.x, y: (index / size.x) % size.y,
                              z: index / (size.x * size.y)) ? 1 : 0
        }
    }

    private func mask(_ values: [UInt8], geometry value: VoxelCenterGeometry? = nil) throws -> BinaryVoxelMask {
        let grid = try value ?? geometry()
        var packed = [UInt8](repeating: 0, count: BinaryVoxelMask.packedByteCount(for: grid.dimensions))
        for (index, value) in values.enumerated() where value != 0 { packed[index / 8] |= 1 << (index % 8) }
        return try BinaryVoxelMask(packedBits: .init(adopting: packed, budget: .init(maximumBytes: packed.count)),
                                   geometry: grid, sourceIdentity: identity(1))
    }

    private func field(_ values: [UInt32], encoding: NativeScalarEncoding = .unsignedInteger32,
                       order: VoxelByteOrder = .littleEndian, geometry value: VoxelCenterGeometry? = nil,
                       sourceTag: UInt8 = 1) throws -> CategoricalLabelVolume {
        var bytes: [UInt8] = []
        for value in values {
            for byte in 0..<encoding.bytesPerComponent {
                let shift = (order == .littleEndian ? byte : encoding.bytesPerComponent - 1 - byte) * 8
                bytes.append(UInt8(truncatingIfNeeded: value >> shift))
            }
        }
        let geometry = try value ?? geometry()
        return try CategoricalLabelVolume(storage: .init(adopting: bytes, budget: .init(maximumBytes: bytes.count)),
            layout: .init(dimensions: geometry.dimensions, encoding: encoding, components: [.init(interpretation: .label)]),
            byteOrder: order, geometry: geometry, sourceIdentity: identity(sourceTag))
    }

    private func identity(_ tag: UInt8) throws -> VoxeliaOpaqueIdentity {
        try VoxeliaOpaqueIdentity(domain: VoxeliaDigestDomain("voxelia.test.categorical-source.v1"), canonicalPayload: [tag])
    }

    private func geometry(dimensions: VolumeDimensions? = nil, origin: FinitePoint3D? = nil,
                          reflected: Bool = false, spacing: VoxelSpacing3D? = nil) throws -> VoxelCenterGeometry {
        try VoxelCenterGeometry(dimensions: dimensions ?? .init(x: 2, y: 2, z: 1),
            origin: origin ?? .init(x: 0, y: 0, z: 0), xDirection: .init(x: reflected ? 0 : 1, y: reflected ? 1 : 0, z: 0),
            yDirection: .init(x: reflected ? 1 : 0, y: reflected ? 0 : 1, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
            spacing: spacing ?? .init(x: 1, y: 1, z: 1))
    }
}
