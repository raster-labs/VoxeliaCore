// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

public enum SpatialField: String, CaseIterable, Hashable, Sendable {
    case pointX
    case pointY
    case pointZ
    case vectorX
    case vectorY
    case vectorZ
    case matrix
    case transformedPoint
    case transformedDirection
}

public enum FrameHandedness: String, CaseIterable, Hashable, Sendable {
    case rightHanded
    case leftHanded
}

public enum SpatialContractError: Error, Equatable, Sendable {
    case nonFiniteValue(field: SpatialField)
    case invalidElementCount(expected: Int, actual: Int)
    case nonAffineTransform
    case singularTransform
    case illConditionedTransform
    case inverseResidualExceeded
    case zeroLengthVector
    case nonUnitVector
    case nonOrthonormalFrame
    case unexpectedHandedness(expected: FrameHandedness, actual: FrameHandedness)
}

@inline(__always)
func canonicalFinite(_ value: Double, field: SpatialField) throws -> Double {
    guard value.isFinite else {
        throw SpatialContractError.nonFiniteValue(field: field)
    }
    return value == 0 ? 0 : value
}
