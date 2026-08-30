// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaInteraction supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaInteraction requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaRendering

public struct InteractionIntent: Hashable, Sendable {
    public let sessionIdentity: InteractionSessionIdentity
    public let gestureIdentity: InteractionGestureIdentity
    public let epoch: InteractionEpoch
    public let revision: InteractionRevision
    public let state: InteractionRenderState
    public let renderPolicyInteractionIdentity: RenderPolicyInteractionIdentity
    public let contentIdentity: VoxeliaDigest

    init(
        sessionIdentity: InteractionSessionIdentity,
        gestureIdentity: InteractionGestureIdentity,
        epoch: InteractionEpoch,
        revision: InteractionRevision,
        state: InteractionRenderState
    ) throws {
        self.sessionIdentity = sessionIdentity
        self.gestureIdentity = gestureIdentity
        self.epoch = epoch
        self.revision = revision
        self.state = state

        var policySourceEncoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain(
                "voxelia.interaction.render-policy-identity-source.v1"
            )
        )
        policySourceEncoder.append(sessionIdentity.digest)
        policySourceEncoder.append(gestureIdentity.digest)
        policySourceEncoder.append(epoch.rawValue)
        renderPolicyInteractionIdentity = try RenderPolicyInteractionIdentity(
            opaqueIdentity: VoxeliaOpaqueIdentity(
                domain: VoxeliaDigestDomain(
                    "voxelia.interaction.render-policy-identity-bridge.v1"
                ),
                canonicalPayload: policySourceEncoder.finalize().bytes
            )
        )

        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.interaction.intent.v1")
        )
        encoder.append(sessionIdentity.digest)
        encoder.append(gestureIdentity.digest)
        encoder.append(epoch.rawValue)
        encoder.append(revision.rawValue)
        encoder.append(state.contentIdentity)
        encoder.append(renderPolicyInteractionIdentity.digest)
        contentIdentity = encoder.finalize()
    }
}

public enum InteractionSuppressionReason: String, Hashable, Sendable {
    case superseded
    case ended
    case explicitlyCancelled
    case sessionClosed
}

public enum InteractionIntentDecision: Hashable, Sendable {
    case current
    case suppressed(InteractionSuppressionReason)
}

public struct InteractionSettledHandoff: Hashable, Sendable {
    public let intent: InteractionIntent
    public let contentIdentity: VoxeliaDigest

    public var state: InteractionRenderState { intent.state }

    init(intent: InteractionIntent) throws {
        self.intent = intent
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.interaction.settled-handoff.v1")
        )
        encoder.append(intent.contentIdentity)
        contentIdentity = encoder.finalize()
    }
}

public enum InteractionSettledHandoffDecision: Hashable, Sendable {
    case admitted
    case suppressed(InteractionSuppressionReason)
}

public struct InteractionCancellation: Hashable, Sendable {
    public let intent: InteractionIntent
    public let reason: InteractionSuppressionReason
    public let contentIdentity: VoxeliaDigest

    init(intent: InteractionIntent, reason: InteractionSuppressionReason) throws {
        self.intent = intent
        self.reason = reason
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.interaction.cancellation.v1")
        )
        encoder.append(intent.contentIdentity)
        encoder.append(reason.rawValue)
        contentIdentity = encoder.finalize()
    }
}

public struct InteractionSessionClosure: Hashable, Sendable {
    public let sessionIdentity: InteractionSessionIdentity
    public let cancellation: InteractionCancellation?
    public let lastEpoch: InteractionEpoch?
    public let contentIdentity: VoxeliaDigest

    init(
        sessionIdentity: InteractionSessionIdentity,
        cancellation: InteractionCancellation?,
        lastEpoch: InteractionEpoch?
    ) throws {
        self.sessionIdentity = sessionIdentity
        self.cancellation = cancellation
        self.lastEpoch = lastEpoch
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.interaction.session-closure.v1")
        )
        encoder.append(sessionIdentity.digest)
        encoder.append(cancellation != nil)
        if let cancellation { encoder.append(cancellation.contentIdentity) }
        encoder.append(lastEpoch != nil)
        if let lastEpoch { encoder.append(lastEpoch.rawValue) }
        contentIdentity = encoder.finalize()
    }
}

public struct InteractionTransactionSnapshot: Hashable, Sendable {
    public let sessionIdentity: InteractionSessionIdentity
    public let activeIntent: InteractionIntent?
    public let settledHandoff: InteractionSettledHandoff?
    public let cancellation: InteractionCancellation?
    public let closure: InteractionSessionClosure?

    public var isClosed: Bool { closure != nil }
}

public actor InteractionTransactionSession {
    public nonisolated let sessionIdentity: InteractionSessionIdentity

    private var lastEpoch: InteractionEpoch?
    private var activeIntent: InteractionIntent?
    private var settledHandoff: InteractionSettledHandoff?
    private var cancellation: InteractionCancellation?
    private var closure: InteractionSessionClosure?

    public init(sessionIdentity: InteractionSessionIdentity) {
        self.sessionIdentity = sessionIdentity
    }

    public func begin(
        gestureIdentity: InteractionGestureIdentity,
        state: InteractionRenderState
    ) throws -> InteractionIntent {
        try requireOpen()
        guard activeIntent == nil else {
            throw InteractionContractError.gestureAlreadyActive
        }
        let epoch: InteractionEpoch
        if let lastEpoch {
            epoch = try lastEpoch.advanced()
        } else {
            epoch = try InteractionEpoch(1)
        }
        let intent = try InteractionIntent(
            sessionIdentity: sessionIdentity,
            gestureIdentity: gestureIdentity,
            epoch: epoch,
            revision: InteractionRevision(1),
            state: state
        )
        self.lastEpoch = epoch
        activeIntent = intent
        settledHandoff = nil
        cancellation = nil
        return intent
    }

    public func update(
        from expectedCurrent: InteractionIntent,
        state: InteractionRenderState
    ) throws -> InteractionIntent {
        try requireOpen()
        let current = try validateCurrent(expectedCurrent)
        let intent = try InteractionIntent(
            sessionIdentity: sessionIdentity,
            gestureIdentity: current.gestureIdentity,
            epoch: current.epoch,
            revision: current.revision.advanced(),
            state: state
        )
        activeIntent = intent
        return intent
    }

    public func end(
        _ expectedCurrent: InteractionIntent
    ) throws -> InteractionSettledHandoff {
        try requireOpen()
        if let settledHandoff, settledHandoff.intent == expectedCurrent {
            return settledHandoff
        }
        let current = try validateCurrent(expectedCurrent)
        let handoff = try InteractionSettledHandoff(intent: current)
        activeIntent = nil
        settledHandoff = handoff
        cancellation = nil
        return handoff
    }

    public func cancel(
        _ expectedCurrent: InteractionIntent
    ) throws -> InteractionCancellation {
        try requireOpen()
        if let cancellation,
           cancellation.reason == .explicitlyCancelled,
           cancellation.intent == expectedCurrent {
            return cancellation
        }
        let current = try validateCurrent(expectedCurrent)
        let cancellation = try InteractionCancellation(
            intent: current,
            reason: .explicitlyCancelled
        )
        activeIntent = nil
        settledHandoff = nil
        self.cancellation = cancellation
        return cancellation
    }

    @discardableResult
    public func close() throws -> InteractionSessionClosure {
        if let closure { return closure }
        let cancellation: InteractionCancellation?
        if let activeIntent {
            cancellation = try InteractionCancellation(
                intent: activeIntent,
                reason: .sessionClosed
            )
        } else {
            cancellation = nil
        }
        let closure = try InteractionSessionClosure(
            sessionIdentity: sessionIdentity,
            cancellation: cancellation,
            lastEpoch: lastEpoch
        )
        activeIntent = nil
        settledHandoff = nil
        self.cancellation = cancellation
        self.closure = closure
        return closure
    }

    public func intentDecision(
        for intent: InteractionIntent
    ) throws -> InteractionIntentDecision {
        try validateSession(intent)
        if closure != nil { return .suppressed(.sessionClosed) }
        if intent == activeIntent { return .current }
        if intent == settledHandoff?.intent { return .suppressed(.ended) }
        if intent == cancellation?.intent,
           let reason = cancellation?.reason {
            return .suppressed(reason)
        }
        return .suppressed(.superseded)
    }

    public func settledHandoffDecision(
        for handoff: InteractionSettledHandoff
    ) throws -> InteractionSettledHandoffDecision {
        try validateSession(handoff.intent)
        if closure != nil { return .suppressed(.sessionClosed) }
        guard handoff == settledHandoff else {
            return .suppressed(.superseded)
        }
        return .admitted
    }

    public func snapshot() -> InteractionTransactionSnapshot {
        InteractionTransactionSnapshot(
            sessionIdentity: sessionIdentity,
            activeIntent: activeIntent,
            settledHandoff: settledHandoff,
            cancellation: cancellation,
            closure: closure
        )
    }

    private func requireOpen() throws {
        guard closure == nil else { throw InteractionContractError.sessionClosed }
    }

    private func validateSession(_ intent: InteractionIntent) throws {
        guard intent.sessionIdentity == sessionIdentity else {
            throw InteractionContractError.sessionIdentityMismatch
        }
    }

    private func validateCurrent(
        _ expectedCurrent: InteractionIntent
    ) throws -> InteractionIntent {
        try validateSession(expectedCurrent)
        guard let activeIntent else {
            throw InteractionContractError.gestureNotActive
        }
        guard expectedCurrent.gestureIdentity == activeIntent.gestureIdentity else {
            throw InteractionContractError.gestureIdentityMismatch
        }
        guard expectedCurrent.epoch == activeIntent.epoch else {
            throw InteractionContractError.epochMismatch
        }
        guard expectedCurrent.revision >= activeIntent.revision else {
            throw InteractionContractError.staleRevision
        }
        guard expectedCurrent.revision == activeIntent.revision else {
            throw InteractionContractError.revisionMismatch
        }
        guard expectedCurrent == activeIntent else {
            throw InteractionContractError.intentMismatch
        }
        return activeIntent
    }
}
