// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public struct VolumeDimensions: Hashable, Sendable {
    public let x: Int
    public let y: Int
    public let z: Int
    public let voxelCount: Int

    public init(x: Int, y: Int, z: Int) throws {
        for (axis, value) in [(VolumeAxis.x, x), (.y, y), (.z, z)] {
            guard value > 0 else {
                throw ImagingContractError.invalidDimension(axis: axis, value: value)
            }
        }
        self.x = x
        self.y = y
        self.z = z
        do {
            voxelCount = try VoxeliaCheckedArithmetic.product(
                [x, y, z], field: VolumeArithmeticField.voxelCount.rawValue)
        } catch {
            throw ImagingContractError.arithmeticOverflow(field: .voxelCount)
        }
    }
}

public enum NativeScalarEncoding: String, CaseIterable, Hashable, Sendable {
    case unsignedInteger8
    case signedInteger8
    case unsignedInteger16
    case signedInteger16
    case unsignedInteger32
    case signedInteger32

    public var bytesPerComponent: Int {
        switch self {
        case .unsignedInteger8, .signedInteger8: 1
        case .unsignedInteger16, .signedInteger16: 2
        case .unsignedInteger32, .signedInteger32: 4
        }
    }

    public var allocatedBits: Int { bytesPerComponent * 8 }

    public var isSigned: Bool {
        switch self {
        case .signedInteger8, .signedInteger16, .signedInteger32: true
        case .unsignedInteger8, .unsignedInteger16, .unsignedInteger32: false
        }
    }
}

public enum VoxelByteOrder: String, CaseIterable, Hashable, Sendable {
    case littleEndian
    case bigEndian
}

public enum VolumeComponentInterpretation: String, CaseIterable, Hashable, Sendable {
    case scalar
    case label
    case red
    case green
    case blue
    case alpha
    case vectorX
    case vectorY
    case vectorZ
}

public struct VolumeComponentMetadata: Hashable, Sendable {
    public let interpretation: VolumeComponentInterpretation

    public init(interpretation: VolumeComponentInterpretation) {
        self.interpretation = interpretation
    }

    public static let scalar = VolumeComponentMetadata(interpretation: .scalar)
}

public struct SignificantBitLayout: Hashable, Sendable {
    public let bitsStored: Int
    public let highBit: Int
    public let allocatedBits: Int

    public init(bitsStored: Int, highBit: Int, allocatedBits: Int) throws {
        guard allocatedBits == 8 || allocatedBits == 16 || allocatedBits == 32,
              bitsStored > 0,
              bitsStored <= allocatedBits,
              highBit >= 0,
              highBit < allocatedBits,
              highBit + 1 >= bitsStored else {
            throw ImagingContractError.invalidSignificantBits(
                bitsStored: bitsStored,
                highBit: highBit,
                allocatedBits: allocatedBits
            )
        }
        self.bitsStored = bitsStored
        self.highBit = highBit
        self.allocatedBits = allocatedBits
    }

    private init(fullWidth allocatedBits: Int) {
        self.bitsStored = allocatedBits
        self.highBit = allocatedBits - 1
        self.allocatedBits = allocatedBits
    }

    public static func fullWidth(for encoding: NativeScalarEncoding) -> SignificantBitLayout {
        SignificantBitLayout(fullWidth: encoding.allocatedBits)
    }

    var lowBit: Int { highBit + 1 - bitsStored }
}

public struct ContiguousVolumeLayout: Hashable, Sendable {
    public let dimensions: VolumeDimensions
    public let encoding: NativeScalarEncoding
    public let componentCount: Int
    public let components: [VolumeComponentMetadata]
    public let componentStrideBytes: Int
    public let xStrideBytes: Int
    public let yStrideBytes: Int
    public let zStrideBytes: Int
    public let voxelCount: Int
    public let byteCount: Int

    public init(
        dimensions: VolumeDimensions,
        encoding: NativeScalarEncoding,
        components: [VolumeComponentMetadata]
    ) throws {
        let componentCount = components.count
        guard (1...4).contains(componentCount) else {
            throw ImagingContractError.invalidComponentCount(actual: componentCount)
        }
        self.dimensions = dimensions
        self.encoding = encoding
        self.componentCount = componentCount
        self.components = components
        componentStrideBytes = encoding.bytesPerComponent
        voxelCount = dimensions.voxelCount
        do {
            xStrideBytes = try VoxeliaCheckedArithmetic.product(
                [componentCount, componentStrideBytes], field: "xStrideBytes")
            yStrideBytes = try VoxeliaCheckedArithmetic.product(
                [dimensions.x, xStrideBytes], field: "yStrideBytes")
            zStrideBytes = try VoxeliaCheckedArithmetic.product(
                [dimensions.y, yStrideBytes], field: "zStrideBytes")
            byteCount = try VoxeliaCheckedArithmetic.product(
                [dimensions.z, zStrideBytes], field: VolumeArithmeticField.byteCount.rawValue)
        } catch {
            throw ImagingContractError.arithmeticOverflow(field: .byteCount)
        }
    }

    public init(
        dimensions: VolumeDimensions,
        encoding: NativeScalarEncoding,
        componentCount: Int
    ) throws {
        guard componentCount >= 0 else {
            throw ImagingContractError.invalidComponentCount(actual: componentCount)
        }
        try self.init(
            dimensions: dimensions,
            encoding: encoding,
            components: Array(repeating: .scalar, count: componentCount)
        )
    }

    public func byteOffset(x: Int, y: Int, z: Int, component: Int = 0) throws -> Int {
        try validate(index: x, axis: .x, upperBound: dimensions.x)
        try validate(index: y, axis: .y, upperBound: dimensions.y)
        try validate(index: z, axis: .z, upperBound: dimensions.z)
        try validate(index: component, axis: .component, upperBound: componentCount)
        do {
            let terms = [
                try VoxeliaCheckedArithmetic.product([x, xStrideBytes], field: "xOffset"),
                try VoxeliaCheckedArithmetic.product([y, yStrideBytes], field: "yOffset"),
                try VoxeliaCheckedArithmetic.product([z, zStrideBytes], field: "zOffset"),
                try VoxeliaCheckedArithmetic.product(
                    [component, componentStrideBytes], field: "componentOffset"),
            ]
            return try VoxeliaCheckedArithmetic.sum(
                terms, field: VolumeArithmeticField.byteOffset.rawValue)
        } catch let error as ImagingContractError {
            throw error
        } catch {
            throw ImagingContractError.arithmeticOverflow(field: .byteOffset)
        }
    }

    private func validate(index: Int, axis: VolumeAxis, upperBound: Int) throws {
        guard (0..<upperBound).contains(index) else {
            throw ImagingContractError.indexOutOfBounds(
                axis: axis, index: index, upperBound: upperBound)
        }
    }
}
