// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCore requires Apple Silicon ARM64.")
#endif

public enum CoreContractError: Error, Equatable, Sendable {
    case invalidDigestByteCount(actual: Int)
    case invalidDigestHex
    case invalidDigestDomain
    case nonFiniteCanonicalScalar
    case negativeArithmeticOperand(field: String)
    case arithmeticOverflow(field: String)
}
