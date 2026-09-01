// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import Foundation
import VoxeliaCore
import VoxeliaImaging

public enum ScalarPresentationContractError: Error, Equatable, Sendable {
    case nonFiniteWindow
    case invalidWindowWidth
    case invalidOutputRange
    case nonFiniteMappingInput
    case tooFewScalarTransferControlPoints(observed: Int)
    case nonFiniteScalarTransferControlPoint(index: Int)
    case scalarTransferOutputOutOfRange(index: Int)
    case scalarTransferScalarsNotStrictlyIncreasing(index: Int)
    case lookupOutputOutOfRange(index: Int)
    case windowRelativeMaterialRequiresWindow
    case windowRelativeMaterialFunctionMismatch
    case nonFiniteResolvedMaterialControlPoint(index: Int)
    case invalidPresentationGeneration
    case presentationGenerationOverflow
    case presentationTargetMismatch
    case presentationTransactionMismatch
    case presentationTransactionAlreadyActive
}

public enum ScalarPresentationRefusalRegistry {
    public static let all: [VoxeliaRefusalIdentity] = [
        row("001", "nonFiniteWindow"),
        row("002", "invalidWindowWidth"),
        row("003", "invalidOutputRange"),
        row("004", "nonFiniteMappingInput"),
        row("005", "tooFewScalarTransferControlPoints"),
        row("006", "nonFiniteScalarTransferControlPoint"),
        row("007", "scalarTransferOutputOutOfRange"),
        row("008", "scalarTransferScalarsNotStrictlyIncreasing"),
        row("009", "lookupOutputOutOfRange"),
        row("010", "windowRelativeMaterialRequiresWindow"),
        row("011", "windowRelativeMaterialFunctionMismatch"),
        row("012", "nonFiniteResolvedMaterialControlPoint"),
        row("013", "invalidPresentationGeneration"),
        row("014", "presentationGenerationOverflow"),
        row("015", "presentationTargetMismatch"),
        row("016", "presentationTransactionMismatch"),
        row("017", "presentationTransactionAlreadyActive"),
    ]

    public static func identity(
        for error: ScalarPresentationContractError
    ) -> VoxeliaRefusalIdentity {
        switch error {
        case .nonFiniteWindow: all[0]
        case .invalidWindowWidth: all[1]
        case .invalidOutputRange: all[2]
        case .nonFiniteMappingInput: all[3]
        case .tooFewScalarTransferControlPoints: all[4]
        case .nonFiniteScalarTransferControlPoint: all[5]
        case .scalarTransferOutputOutOfRange: all[6]
        case .scalarTransferScalarsNotStrictlyIncreasing: all[7]
        case .lookupOutputOutOfRange: all[8]
        case .windowRelativeMaterialRequiresWindow: all[9]
        case .windowRelativeMaterialFunctionMismatch: all[10]
        case .nonFiniteResolvedMaterialControlPoint: all[11]
        case .invalidPresentationGeneration: all[12]
        case .presentationGenerationOverflow: all[13]
        case .presentationTargetMismatch: all[14]
        case .presentationTransactionMismatch: all[15]
        case .presentationTransactionAlreadyActive: all[16]
        }
    }

    private static func row(_ suffix: String, _ caseName: String) -> VoxeliaRefusalIdentity {
        VoxeliaRefusalIdentity(
            code: "VOX-SPM-\(suffix)",
            severity: .safety,
            typeName: "ScalarPresentationContractError",
            caseName: caseName
        )
    }
}

public struct ScalarOutputRange: Hashable, Sendable {
    public static let normalized = ScalarOutputRange(uncheckedLowerBound: 0, upperBound: 1)

    public let lowerBound: Double
    public let upperBound: Double

    public init(lowerBound: Double, upperBound: Double) throws {
        guard lowerBound.isFinite, upperBound.isFinite, lowerBound < upperBound else {
            throw ScalarPresentationContractError.invalidOutputRange
        }
        self.lowerBound = lowerBound == 0 ? 0 : lowerBound
        self.upperBound = upperBound == 0 ? 0 : upperBound
    }

    private init(uncheckedLowerBound lowerBound: Double, upperBound: Double) {
        self.lowerBound = lowerBound
        self.upperBound = upperBound
    }

    public func contains(_ value: Double) -> Bool {
        value.isFinite && value >= lowerBound && value <= upperBound
    }

    func value(at normalized: Double, polarity: PresentationPolarity) -> Double {
        let directed = polarity == .lowValuesDark ? normalized : 1 - normalized
        let result = lowerBound + directed * (upperBound - lowerBound)
        return result == 0 ? 0 : result
    }

    func inverted(_ value: Double) -> Double {
        let result = lowerBound + upperBound - value
        return result == 0 ? 0 : result
    }
}

public enum WindowFunction: UInt8, Hashable, Sendable {
    /// Half-sample-offset linear mapping with a width-one threshold.
    case linear = 0
    /// Symmetric centre/width linear mapping.
    case linearExact = 1
    /// Logistic mapping with slope factor four.
    case sigmoid = 2
}

/// Post-display-mapping polarity. Every mapping evaluates its scalar value
/// first and applies this stage exactly once; bridges must not pre-invert data.
public enum PresentationPolarity: UInt8, Hashable, Sendable {
    case lowValuesDark = 0
    case lowValuesBright = 1
}

public struct WindowMapping: Hashable, Sendable {
    public let centre: Double
    public let width: Double
    public let function: WindowFunction
    public let outputRange: ScalarOutputRange
    public let polarity: PresentationPolarity
    public let contentIdentity: VoxeliaDigest

    public init(
        centre: Double,
        width: Double,
        function: WindowFunction,
        outputRange: ScalarOutputRange = .normalized,
        polarity: PresentationPolarity = .lowValuesDark
    ) throws {
        guard centre.isFinite, width.isFinite else {
            throw ScalarPresentationContractError.nonFiniteWindow
        }
        switch function {
        case .linear:
            guard width >= 1 else {
                throw ScalarPresentationContractError.invalidWindowWidth
            }
        case .linearExact, .sigmoid:
            guard width > 0 else {
                throw ScalarPresentationContractError.invalidWindowWidth
            }
        }
        self.centre = centre == 0 ? 0 : centre
        self.width = width
        self.function = function
        self.outputRange = outputRange
        self.polarity = polarity
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.window-mapping.v1")
        )
        try encoder.append(self.centre)
        try encoder.append(width)
        encoder.append(function.rawValue)
        try encoder.append(outputRange.lowerBound)
        try encoder.append(outputRange.upperBound)
        encoder.append(polarity.rawValue)
        contentIdentity = encoder.finalize()
    }

    public func apply(to input: Double) throws -> Double {
        guard input.isFinite else {
            throw ScalarPresentationContractError.nonFiniteMappingInput
        }
        let normalized: Double
        switch function {
        case .linear:
            if width == 1 {
                normalized = input <= centre - 0.5 ? 0 : 1
            } else {
                let lower = centre - 0.5 - (width - 1) / 2
                let upper = centre - 0.5 + (width - 1) / 2
                if input <= lower {
                    normalized = 0
                } else if input > upper {
                    normalized = 1
                } else {
                    normalized = (input - (centre - 0.5)) / (width - 1) + 0.5
                }
            }
        case .linearExact:
            let lower = centre - width / 2
            let upper = centre + width / 2
            if input <= lower {
                normalized = 0
            } else if input > upper {
                normalized = 1
            } else {
                normalized = (input - centre) / width + 0.5
            }
        case .sigmoid:
            let exponent = 4 * (input - centre) / width
            if exponent >= 0 {
                normalized = 1 / (1 + Foundation.exp(-exponent))
            } else {
                let value = Foundation.exp(exponent)
                normalized = value / (1 + value)
            }
        }
        return outputRange.value(at: min(1, max(0, normalized)), polarity: polarity)
    }
}

/// Display LUT whose entries are already expressed in `outputRange`. Source
/// bridges must normalise encoded LUT entries before constructing this value.
public struct ScalarLookupDisplayMapping: Hashable, Sendable {
    public let table: ScalarLookupTable
    public let outputRange: ScalarOutputRange
    public let polarity: PresentationPolarity
    public let contentIdentity: VoxeliaDigest

    public init(
        table: ScalarLookupTable,
        outputRange: ScalarOutputRange,
        polarity: PresentationPolarity = .lowValuesDark
    ) throws {
        for (index, value) in table.values.enumerated() where !outputRange.contains(value) {
            throw ScalarPresentationContractError.lookupOutputOutOfRange(index: index)
        }
        self.table = table
        self.outputRange = outputRange
        self.polarity = polarity
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.scalar-lookup-display.v1")
        )
        encoder.append(table.contentIdentity)
        try encoder.append(outputRange.lowerBound)
        try encoder.append(outputRange.upperBound)
        encoder.append(polarity.rawValue)
        contentIdentity = encoder.finalize()
    }

    public func apply(to input: Double) throws -> Double {
        let value = try table.apply(to: input)
        return polarity == .lowValuesDark ? value : outputRange.inverted(value)
    }
}

public struct ScalarTransferControlPoint: Hashable, Sendable {
    public let scalar: Double
    public let output: Double

    public init(scalar: Double, output: Double) {
        self.scalar = scalar
        self.output = output
    }
}

public struct ScalarTransferFunction: Hashable, Sendable {
    public let controlPoints: [ScalarTransferControlPoint]
    public let outputRange: ScalarOutputRange
    public let polarity: PresentationPolarity
    public let contentIdentity: VoxeliaDigest

    public init(
        controlPoints: [ScalarTransferControlPoint],
        outputRange: ScalarOutputRange,
        polarity: PresentationPolarity = .lowValuesDark
    ) throws {
        guard controlPoints.count >= 2 else {
            throw ScalarPresentationContractError.tooFewScalarTransferControlPoints(
                observed: controlPoints.count
            )
        }
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.scalar-transfer-function.v1")
        )
        encoder.append(UInt64(controlPoints.count))
        for (index, point) in controlPoints.enumerated() {
            guard point.scalar.isFinite, point.output.isFinite else {
                throw ScalarPresentationContractError.nonFiniteScalarTransferControlPoint(
                    index: index
                )
            }
            guard outputRange.contains(point.output) else {
                throw ScalarPresentationContractError.scalarTransferOutputOutOfRange(index: index)
            }
            if index > 0, point.scalar <= controlPoints[index - 1].scalar {
                throw ScalarPresentationContractError.scalarTransferScalarsNotStrictlyIncreasing(
                    index: index
                )
            }
            try encoder.append(point.scalar)
            try encoder.append(point.output)
        }
        self.controlPoints = controlPoints.map {
            ScalarTransferControlPoint(
                scalar: $0.scalar == 0 ? 0 : $0.scalar,
                output: $0.output == 0 ? 0 : $0.output
            )
        }
        self.outputRange = outputRange
        self.polarity = polarity
        try encoder.append(outputRange.lowerBound)
        try encoder.append(outputRange.upperBound)
        encoder.append(polarity.rawValue)
        contentIdentity = encoder.finalize()
    }

    public func apply(to input: Double) throws -> Double {
        guard input.isFinite else {
            throw ScalarPresentationContractError.nonFiniteMappingInput
        }
        guard let first = controlPoints.first, let last = controlPoints.last else {
            throw ScalarPresentationContractError.tooFewScalarTransferControlPoints(
                observed: controlPoints.count
            )
        }
        let value: Double
        if input <= first.scalar {
            value = first.output
        } else if input >= last.scalar {
            value = last.output
        } else {
            var lower = 0
            var upper = controlPoints.count - 1
            while upper - lower > 1 {
                let middle = lower + (upper - lower) / 2
                if input < controlPoints[middle].scalar {
                    upper = middle
                } else {
                    lower = middle
                }
            }
            let low = controlPoints[lower]
            let high = controlPoints[upper]
            let fraction = (input - low.scalar) / (high.scalar - low.scalar)
            value = low.output + (high.output - low.output) * fraction
        }
        return polarity == .lowValuesDark ? value : outputRange.inverted(value)
    }
}

public enum ScalarDisplayMapping: Hashable, Sendable {
    case window(WindowMapping)
    case lookupTable(ScalarLookupDisplayMapping)
    case transferFunction(ScalarTransferFunction)

    public var contentIdentity: VoxeliaDigest {
        switch self {
        case .window(let value): value.contentIdentity
        case .lookupTable(let value): value.contentIdentity
        case .transferFunction(let value): value.contentIdentity
        }
    }

    public var window: WindowMapping? {
        guard case .window(let value) = self else { return nil }
        return value
    }

    public func apply(to input: Double) throws -> Double {
        switch self {
        case .window(let value): try value.apply(to: input)
        case .lookupTable(let value): try value.apply(to: input)
        case .transferFunction(let value): try value.apply(to: input)
        }
    }
}
