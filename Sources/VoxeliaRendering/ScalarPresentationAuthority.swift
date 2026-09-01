// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public struct ScalarPresentationTargetIdentity: Hashable, Sendable, CustomStringConvertible {
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.scalar-presentation-target.v1")
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }

    public var description: String { digest.hex }
}

public struct ScalarPresentationTransactionIdentity: Hashable, Sendable,
    CustomStringConvertible
{
    public let digest: VoxeliaDigest

    public init(opaqueIdentity: VoxeliaOpaqueIdentity) throws {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(
                "voxelia.rendering.scalar-presentation-transaction.v1"
            )
        )
        encoder.append(opaqueIdentity.domain.rawValue)
        encoder.append(opaqueIdentity.digest)
        digest = encoder.finalize()
    }

    public var description: String { digest.hex }
}

public struct ScalarPresentationGeneration: Hashable, Comparable, Sendable {
    public let rawValue: UInt64

    public init(_ rawValue: UInt64) throws {
        guard rawValue > 0 else {
            throw ScalarPresentationContractError.invalidPresentationGeneration
        }
        self.rawValue = rawValue
    }

    public func advanced() throws -> ScalarPresentationGeneration {
        let (next, overflow) = rawValue.addingReportingOverflow(1)
        guard !overflow else {
            throw ScalarPresentationContractError.presentationGenerationOverflow
        }
        return try ScalarPresentationGeneration(next)
    }

    public static func < (
        lhs: ScalarPresentationGeneration,
        rhs: ScalarPresentationGeneration
    ) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct ScalarPresentationSnapshot: Hashable, Sendable {
    public let targetIdentity: ScalarPresentationTargetIdentity
    public let generation: ScalarPresentationGeneration
    public let mapping: ScalarPresentationMapping
    public let resolvedMaterialTransferFunction: RenderTransferFunction?
    public let contentIdentity: VoxeliaDigest

    fileprivate init(
        targetIdentity: ScalarPresentationTargetIdentity,
        generation: ScalarPresentationGeneration,
        mapping: ScalarPresentationMapping
    ) throws {
        self.targetIdentity = targetIdentity
        self.generation = generation
        self.mapping = mapping
        resolvedMaterialTransferFunction = try mapping.resolvedMaterialTransferFunction()
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.rendering.scalar-presentation-snapshot.v1")
        )
        encoder.append(targetIdentity.digest)
        encoder.append(generation.rawValue)
        encoder.append(mapping.contentIdentity)
        contentIdentity = encoder.finalize()
    }
}

public struct ScalarPresentationTransaction: Hashable, Sendable {
    public let targetIdentity: ScalarPresentationTargetIdentity
    public let transactionIdentity: ScalarPresentationTransactionIdentity
    public let beginGeneration: ScalarPresentationGeneration
    public let beginMapping: ScalarPresentationMapping
    public let contentIdentity: VoxeliaDigest

    fileprivate init(
        targetIdentity: ScalarPresentationTargetIdentity,
        transactionIdentity: ScalarPresentationTransactionIdentity,
        beginSnapshot: ScalarPresentationSnapshot
    ) throws {
        self.targetIdentity = targetIdentity
        self.transactionIdentity = transactionIdentity
        beginGeneration = beginSnapshot.generation
        beginMapping = beginSnapshot.mapping
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(
                "voxelia.rendering.scalar-presentation-transaction-permit.v1"
            )
        )
        encoder.append(targetIdentity.digest)
        encoder.append(transactionIdentity.digest)
        encoder.append(beginSnapshot.contentIdentity)
        contentIdentity = encoder.finalize()
    }
}

public enum ScalarPresentationSuppressionReason: Hashable, Sendable {
    case stale(
        expected: ScalarPresentationGeneration,
        actual: ScalarPresentationGeneration
    )
    case committed
    case cancelled
    case superseded
    case closed
}

public enum ScalarPresentationBeginDecision: Hashable, Sendable {
    case begun(ScalarPresentationTransaction)
    case suppressed(ScalarPresentationSuppressionReason)
}

public enum ScalarPresentationMutationDecision: Hashable, Sendable {
    case applied(ScalarPresentationSnapshot)
    case suppressed(ScalarPresentationSuppressionReason)
}

public struct ScalarPresentationAuthoritySnapshot: Hashable, Sendable {
    public let targetIdentity: ScalarPresentationTargetIdentity
    public let current: ScalarPresentationSnapshot
    public let resetMappingIdentity: VoxeliaDigest
    public let activeTransactionIdentity: ScalarPresentationTransactionIdentity?
    public let isClosed: Bool
}

/// Target-scoped authority for immutable scalar presentation state. It owns no
/// source bytes, decoder, resident allocation, backend, or application policy.
public actor ScalarPresentationAuthority {
    public nonisolated let targetIdentity: ScalarPresentationTargetIdentity

    private enum TerminalTransactionReason {
        case committed
        case cancelled
        case closed

        var suppression: ScalarPresentationSuppressionReason {
            switch self {
            case .committed: .committed
            case .cancelled: .cancelled
            case .closed: .closed
            }
        }
    }

    private var current: ScalarPresentationSnapshot
    private let resetMapping: ScalarPresentationMapping
    private var activeTransaction: ScalarPresentationTransaction?
    private var lastTerminalTransaction: (
        identity: ScalarPresentationTransactionIdentity,
        reason: TerminalTransactionReason
    )?
    private var isClosed = false

    public init(
        targetIdentity: ScalarPresentationTargetIdentity,
        initialMapping: ScalarPresentationMapping,
        resetMapping: ScalarPresentationMapping
    ) throws {
        self.targetIdentity = targetIdentity
        self.resetMapping = resetMapping
        current = try ScalarPresentationSnapshot(
            targetIdentity: targetIdentity,
            generation: ScalarPresentationGeneration(1),
            mapping: initialMapping
        )
        _ = try resetMapping.resolvedMaterialTransferFunction()
    }

    public func begin(
        transactionIdentity: ScalarPresentationTransactionIdentity,
        targetIdentity: ScalarPresentationTargetIdentity,
        expectedGeneration: ScalarPresentationGeneration
    ) throws -> ScalarPresentationBeginDecision {
        guard targetIdentity == self.targetIdentity else {
            throw ScalarPresentationContractError.presentationTargetMismatch
        }
        guard !isClosed else { return .suppressed(.closed) }
        guard expectedGeneration == current.generation else {
            return .suppressed(
                .stale(expected: expectedGeneration, actual: current.generation)
            )
        }
        guard activeTransaction == nil else {
            throw ScalarPresentationContractError.presentationTransactionAlreadyActive
        }
        let transaction = try ScalarPresentationTransaction(
            targetIdentity: targetIdentity,
            transactionIdentity: transactionIdentity,
            beginSnapshot: current
        )
        activeTransaction = transaction
        return .begun(transaction)
    }

    public func update(
        _ transaction: ScalarPresentationTransaction,
        expectedGeneration: ScalarPresentationGeneration,
        mapping: ScalarPresentationMapping
    ) throws -> ScalarPresentationMutationDecision {
        if let suppression = try validate(
            transaction,
            expectedGeneration: expectedGeneration
        ) {
            return .suppressed(suppression)
        }
        let successor = try makeSuccessor(mapping: mapping)
        current = successor
        return .applied(successor)
    }

    public func commit(
        _ transaction: ScalarPresentationTransaction,
        expectedGeneration: ScalarPresentationGeneration
    ) throws -> ScalarPresentationMutationDecision {
        if let suppression = try validate(
            transaction,
            expectedGeneration: expectedGeneration
        ) {
            return .suppressed(suppression)
        }
        activeTransaction = nil
        lastTerminalTransaction = (transaction.transactionIdentity, .committed)
        return .applied(current)
    }

    /// Restores the exact mapping captured by begin as a successor generation,
    /// making every in-flight update generation stale without mutating source.
    public func cancel(
        _ transaction: ScalarPresentationTransaction,
        expectedGeneration: ScalarPresentationGeneration
    ) throws -> ScalarPresentationMutationDecision {
        if let suppression = try validate(
            transaction,
            expectedGeneration: expectedGeneration
        ) {
            return .suppressed(suppression)
        }
        let successor = try makeSuccessor(mapping: transaction.beginMapping)
        current = successor
        activeTransaction = nil
        lastTerminalTransaction = (transaction.transactionIdentity, .cancelled)
        return .applied(successor)
    }

    /// Applies the controlled reset mapping through the same successor path.
    public func reset(
        targetIdentity: ScalarPresentationTargetIdentity,
        expectedGeneration: ScalarPresentationGeneration
    ) throws -> ScalarPresentationMutationDecision {
        guard targetIdentity == self.targetIdentity else {
            throw ScalarPresentationContractError.presentationTargetMismatch
        }
        guard !isClosed else { return .suppressed(.closed) }
        guard activeTransaction == nil else {
            throw ScalarPresentationContractError.presentationTransactionAlreadyActive
        }
        guard expectedGeneration == current.generation else {
            return .suppressed(
                .stale(expected: expectedGeneration, actual: current.generation)
            )
        }
        let successor = try makeSuccessor(mapping: resetMapping)
        current = successor
        return .applied(successor)
    }

    @discardableResult
    public func close() -> ScalarPresentationAuthoritySnapshot {
        if let activeTransaction {
            lastTerminalTransaction = (activeTransaction.transactionIdentity, .closed)
        }
        activeTransaction = nil
        isClosed = true
        return snapshot()
    }

    public func snapshot() -> ScalarPresentationAuthoritySnapshot {
        ScalarPresentationAuthoritySnapshot(
            targetIdentity: targetIdentity,
            current: current,
            resetMappingIdentity: resetMapping.contentIdentity,
            activeTransactionIdentity: activeTransaction?.transactionIdentity,
            isClosed: isClosed
        )
    }

    private func validate(
        _ transaction: ScalarPresentationTransaction,
        expectedGeneration: ScalarPresentationGeneration
    ) throws -> ScalarPresentationSuppressionReason? {
        guard transaction.targetIdentity == targetIdentity else {
            throw ScalarPresentationContractError.presentationTargetMismatch
        }
        guard !isClosed else { return .closed }
        guard let activeTransaction else {
            if lastTerminalTransaction?.identity == transaction.transactionIdentity {
                return lastTerminalTransaction?.reason.suppression
            }
            return .superseded
        }
        guard activeTransaction == transaction else {
            throw ScalarPresentationContractError.presentationTransactionMismatch
        }
        guard expectedGeneration == current.generation else {
            return .stale(expected: expectedGeneration, actual: current.generation)
        }
        return nil
    }

    private func makeSuccessor(
        mapping: ScalarPresentationMapping
    ) throws -> ScalarPresentationSnapshot {
        try ScalarPresentationSnapshot(
            targetIdentity: targetIdentity,
            generation: current.generation.advanced(),
            mapping: mapping
        )
    }
}
