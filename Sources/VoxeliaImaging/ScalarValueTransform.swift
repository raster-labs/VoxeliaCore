// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public enum ScalarValueTransformContractError: Error, Equatable, Sendable {
    case nonFiniteAffineTransform
    case zeroAffineScale
    case emptyLookupTable
    case lookupTableEntryLimitExceeded(maximum: Int, observed: Int)
    case invalidLookupInputStep
    case nonFiniteLookupValue(index: Int)
    case nonFiniteTransformInput
    case nonFiniteTransformedValue
    case invertedStoredValueExclusion
}

public enum ScalarValueTransformRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", "nonFiniteAffineTransform"),
        row("002", "zeroAffineScale"),
        row("003", "emptyLookupTable"),
        row("004", "lookupTableEntryLimitExceeded"),
        row("005", "invalidLookupInputStep"),
        row("006", "nonFiniteLookupValue"),
        row("007", "nonFiniteTransformInput"),
        row("008", "nonFiniteTransformedValue"),
        row("009", "invertedStoredValueExclusion"),
    ]

    public static func identity(
        for error: ScalarValueTransformContractError
    ) -> VoxeliaRefusalIdentity {
        switch error {
        case .nonFiniteAffineTransform: all[0]
        case .zeroAffineScale: all[1]
        case .emptyLookupTable: all[2]
        case .lookupTableEntryLimitExceeded: all[3]
        case .invalidLookupInputStep: all[4]
        case .nonFiniteLookupValue: all[5]
        case .nonFiniteTransformInput: all[6]
        case .nonFiniteTransformedValue: all[7]
        case .invertedStoredValueExclusion: all[8]
        }
    }

    private static func row(_ suffix: String, _ caseName: String) -> VoxeliaRefusalIdentity {
        VoxeliaRefusalIdentity(
            code: "VOX-SVT-\(suffix)",
            severity: .safety,
            typeName: "ScalarValueTransformContractError",
            caseName: caseName
        )
    }
}

public struct ScalarAffineValueTransform: Hashable, Sendable {
    public let scale: Double
    public let offset: Double
    public let contentIdentity: VoxeliaDigest

    public init(scale: Double, offset: Double) throws {
        guard scale.isFinite, offset.isFinite else {
            throw ScalarValueTransformContractError.nonFiniteAffineTransform
        }
        guard scale != 0 else {
            throw ScalarValueTransformContractError.zeroAffineScale
        }
        self.scale = scale
        self.offset = offset == 0 ? 0 : offset
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.imaging.scalar-affine-transform.v1")
        )
        try encoder.append(scale)
        try encoder.append(self.offset)
        contentIdentity = encoder.finalize()
    }

    public func apply(to input: Double) throws -> Double {
        guard input.isFinite else {
            throw ScalarValueTransformContractError.nonFiniteTransformInput
        }
        let result = input * scale + offset
        guard result.isFinite else {
            throw ScalarValueTransformContractError.nonFiniteTransformedValue
        }
        return result == 0 ? 0 : result
    }
}

public enum ScalarLookupInterpolation: UInt8, Hashable, Sendable {
    case nearest = 0
    case linear = 1
}

/// A bounded, uniformly sampled scalar lookup table with explicit interpolation
/// and endpoint clamping. No source-format semantics enter this contract.
public struct ScalarLookupTable: Hashable, Sendable {
    public static let maximumEntryCount = 1_048_576

    public let inputOrigin: Double
    public let inputStep: Double
    public let values: [Double]
    public let interpolation: ScalarLookupInterpolation
    public let contentIdentity: VoxeliaDigest

    public init(
        inputOrigin: Double,
        inputStep: Double,
        values: [Double],
        interpolation: ScalarLookupInterpolation
    ) throws {
        guard inputOrigin.isFinite, inputStep.isFinite, inputStep > 0 else {
            throw ScalarValueTransformContractError.invalidLookupInputStep
        }
        guard !values.isEmpty else {
            throw ScalarValueTransformContractError.emptyLookupTable
        }
        guard values.count <= Self.maximumEntryCount else {
            throw ScalarValueTransformContractError.lookupTableEntryLimitExceeded(
                maximum: Self.maximumEntryCount,
                observed: values.count
            )
        }
        for (index, value) in values.enumerated() where !value.isFinite {
            throw ScalarValueTransformContractError.nonFiniteLookupValue(index: index)
        }
        self.inputOrigin = inputOrigin == 0 ? 0 : inputOrigin
        self.inputStep = inputStep
        self.values = values.map { $0 == 0 ? 0 : $0 }
        self.interpolation = interpolation
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.imaging.scalar-lookup-table.v1")
        )
        try encoder.append(self.inputOrigin)
        try encoder.append(inputStep)
        encoder.append(interpolation.rawValue)
        encoder.append(UInt64(values.count))
        for value in self.values { try encoder.append(value) }
        contentIdentity = encoder.finalize()
    }

    public func apply(to input: Double) throws -> Double {
        guard input.isFinite else {
            throw ScalarValueTransformContractError.nonFiniteTransformInput
        }
        guard values.count > 1 else { return values[0] }
        let coordinate = (input - inputOrigin) / inputStep
        guard coordinate.isFinite else {
            throw ScalarValueTransformContractError.nonFiniteTransformedValue
        }
        if coordinate <= 0 { return values[0] }
        let lastIndex = values.count - 1
        if coordinate >= Double(lastIndex) { return values[lastIndex] }
        switch interpolation {
        case .nearest:
            return values[Int(coordinate.rounded(.toNearestOrAwayFromZero))]
        case .linear:
            let lowerIndex = Int(coordinate.rounded(.down))
            let upperIndex = lowerIndex + 1
            let fraction = coordinate - Double(lowerIndex)
            let result = values[lowerIndex] + (values[upperIndex] - values[lowerIndex]) * fraction
            guard result.isFinite else {
                throw ScalarValueTransformContractError.nonFiniteTransformedValue
            }
            return result == 0 ? 0 : result
        }
    }
}

public enum ScalarValueTransform: Hashable, Sendable {
    case identity
    case affine(ScalarAffineValueTransform)
    case lookupTable(ScalarLookupTable)

    public func apply(toStoredValue storedValue: Int64) throws -> Double {
        let input = Double(storedValue)
        switch self {
        case .identity:
            return input
        case .affine(let transform):
            return try transform.apply(to: input)
        case .lookupTable(let table):
            return try table.apply(to: input)
        }
    }
}

/// Stored-value exclusion evaluated before any modality/value transformation.
public struct ScalarStoredValueExclusion: Hashable, Sendable {
    public static let none = ScalarStoredValueExclusion(lowerBound: nil, upperBound: nil)

    public let lowerBound: Int64?
    public let upperBound: Int64?

    public init(inclusiveLowerBound: Int64, upperBound: Int64) throws {
        guard inclusiveLowerBound <= upperBound else {
            throw ScalarValueTransformContractError.invertedStoredValueExclusion
        }
        lowerBound = inclusiveLowerBound
        self.upperBound = upperBound
    }

    private init(lowerBound: Int64?, upperBound: Int64?) {
        self.lowerBound = lowerBound
        self.upperBound = upperBound
    }

    public func excludes(_ storedValue: Int64) -> Bool {
        guard let lowerBound, let upperBound else { return false }
        return (lowerBound...upperBound).contains(storedValue)
    }
}

/// Immutable value pipeline. A nil result means the stored sample was excluded
/// before transformation and must not participate in presentation mapping.
public struct ScalarValuePipeline: Hashable, Sendable {
    public let inputDomain: ScalarValueDomainDescriptor
    public let outputDomain: ScalarValueDomainDescriptor
    public let transform: ScalarValueTransform
    public let storedValueExclusion: ScalarStoredValueExclusion
    public let provenance: ScalarProvenanceIdentity?
    public let contentIdentity: VoxeliaDigest

    public init(
        inputDomain: ScalarValueDomainDescriptor,
        outputDomain: ScalarValueDomainDescriptor,
        transform: ScalarValueTransform,
        storedValueExclusion: ScalarStoredValueExclusion = .none,
        provenance: ScalarProvenanceIdentity? = nil
    ) throws {
        self.inputDomain = inputDomain
        self.outputDomain = outputDomain
        self.transform = transform
        self.storedValueExclusion = storedValueExclusion
        self.provenance = provenance
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.imaging.scalar-value-pipeline.v1")
        )
        encoder.append(inputDomain.contentIdentity)
        encoder.append(outputDomain.contentIdentity)
        switch transform {
        case .identity:
            encoder.append(UInt8(0))
        case .affine(let affine):
            encoder.append(UInt8(1))
            encoder.append(affine.contentIdentity)
        case .lookupTable(let table):
            encoder.append(UInt8(2))
            encoder.append(table.contentIdentity)
        }
        encoder.append(storedValueExclusion.lowerBound != nil)
        if let lowerBound = storedValueExclusion.lowerBound { encoder.append(lowerBound) }
        if let upperBound = storedValueExclusion.upperBound { encoder.append(upperBound) }
        encoder.append(provenance != nil)
        if let provenance { encoder.append(provenance.digest) }
        contentIdentity = encoder.finalize()
    }

    public func apply(toStoredValue storedValue: Int64) throws -> Double? {
        guard !storedValueExclusion.excludes(storedValue) else { return nil }
        return try transform.apply(toStoredValue: storedValue)
    }
}

public extension ScalarAffineValueTransform {
    init(_ calibration: LinearCalibration) throws {
        try self.init(scale: calibration.slope, offset: calibration.intercept)
    }
}
