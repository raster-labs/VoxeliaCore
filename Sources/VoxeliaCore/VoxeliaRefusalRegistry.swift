// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCore requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

public enum VoxeliaRefusalSeverity: String, CaseIterable, Hashable, Sendable {
    case safety
    case operational
}

public struct VoxeliaRefusalIdentity: Hashable, Sendable {
    public let code: String
    public let severity: VoxeliaRefusalSeverity
    public let typeName: String
    public let caseName: String

    public init(
        code: String,
        severity: VoxeliaRefusalSeverity,
        typeName: String,
        caseName: String
    ) {
        self.code = code
        self.severity = severity
        self.typeName = typeName
        self.caseName = caseName
    }
}

public enum VoxeliaRefusalRegistry {
    private static let spa001 = row("VOX-SPA-001", .safety, "SpatialContractError", "nonFiniteValue")
    private static let spa002 = row("VOX-SPA-002", .operational, "SpatialContractError", "invalidElementCount")
    private static let spa003 = row("VOX-SPA-003", .safety, "SpatialContractError", "nonAffineTransform")
    private static let spa004 = row("VOX-SPA-004", .safety, "SpatialContractError", "singularTransform")
    private static let spa005 = row("VOX-SPA-005", .safety, "SpatialContractError", "illConditionedTransform")
    private static let spa006 = row("VOX-SPA-006", .safety, "SpatialContractError", "inverseResidualExceeded")
    private static let spa007 = row("VOX-SPA-007", .safety, "SpatialContractError", "zeroLengthVector")
    private static let spa008 = row("VOX-SPA-008", .safety, "SpatialContractError", "nonUnitVector")
    private static let spa009 = row("VOX-SPA-009", .safety, "SpatialContractError", "nonOrthonormalFrame")
    private static let spa010 = row("VOX-SPA-010", .safety, "SpatialContractError", "unexpectedHandedness")
    private static let cor001 = row("VOX-COR-001", .operational, "CoreContractError", "invalidDigestByteCount")
    private static let cor002 = row("VOX-COR-002", .operational, "CoreContractError", "invalidDigestHex")
    private static let cor003 = row("VOX-COR-003", .operational, "CoreContractError", "invalidDigestDomain")
    private static let cor004 = row("VOX-COR-004", .safety, "CoreContractError", "nonFiniteCanonicalScalar")
    private static let cor005 = row("VOX-COR-005", .operational, "CoreContractError", "negativeArithmeticOperand")
    private static let cor006 = row("VOX-COR-006", .operational, "CoreContractError", "arithmeticOverflow")

    public static let all: [VoxeliaRefusalIdentity] = [
        spa001, spa002, spa003, spa004, spa005, spa006, spa007, spa008,
        spa009, spa010, cor001, cor002, cor003, cor004, cor005, cor006,
    ]

    public static func identity(for error: any Error) -> VoxeliaRefusalIdentity? {
        if let error = error as? SpatialContractError {
            switch error {
            case .nonFiniteValue: spa001
            case .invalidElementCount: spa002
            case .nonAffineTransform: spa003
            case .singularTransform: spa004
            case .illConditionedTransform: spa005
            case .inverseResidualExceeded: spa006
            case .zeroLengthVector: spa007
            case .nonUnitVector: spa008
            case .nonOrthonormalFrame: spa009
            case .unexpectedHandedness: spa010
            }
        } else if let error = error as? CoreContractError {
            switch error {
            case .invalidDigestByteCount: cor001
            case .invalidDigestHex: cor002
            case .invalidDigestDomain: cor003
            case .nonFiniteCanonicalScalar: cor004
            case .negativeArithmeticOperand: cor005
            case .arithmeticOverflow: cor006
            }
        } else {
            nil
        }
    }

    public static func describe(_ error: any Error) -> String {
        guard let identity = identity(for: error) else {
            return String(describing: error)
        }
        return "[\(identity.code)] \(String(describing: error))"
    }

    private static func row(
        _ code: String,
        _ severity: VoxeliaRefusalSeverity,
        _ typeName: String,
        _ caseName: String
    ) -> VoxeliaRefusalIdentity {
        VoxeliaRefusalIdentity(
            code: code,
            severity: severity,
            typeName: typeName,
            caseName: caseName
        )
    }
}
