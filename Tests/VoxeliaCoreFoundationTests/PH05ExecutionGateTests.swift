// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaExecution
import VoxeliaRendering
import VoxeliaSpatial

@Suite("PH05 generation and cancellation contract")
struct PH05ExecutionGateTests {
    private func digest(_ label: String) throws -> VoxeliaDigest {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.tests.ph05.workload.v1")
        )
        encoder.append(label)
        return encoder.finalize()
    }

    private func session(_ label: String) throws -> ExecutionSessionIdentity {
        try ExecutionSessionIdentity(
            opaqueIdentity: VoxeliaOpaqueIdentity(
                domain: VoxeliaDigestDomain("voxelia.tests.ph05.session-seed.v1"),
                canonicalPayload: Array(label.utf8)
            )
        )
    }

    @Test("generation is nonzero, monotonic and checked at overflow")
    func generationContract() throws {
        #expect(throws: ExecutionContractError.invalidGeneration(0)) {
            try ExecutionGeneration(0)
        }
        let first = try ExecutionGeneration(1)
        #expect(try first.advanced().rawValue == 2)
        let maximum = try ExecutionGeneration(UInt64.max)
        #expect(throws: ExecutionContractError.generationOverflow) {
            try maximum.advanced()
        }
    }

    @Test("latest submission supersedes earlier work without classifying it as failure")
    func latestWins() async throws {
        let gate = LatestWinsExecutionGate(sessionIdentity: try session("latest"))
        let first = try await gate.submit(workloadIdentity: digest("first"))
        #expect(first.generation.rawValue == 1)
        #expect(try await gate.admissionDecision(for: first) == .admitted)

        let second = try await gate.submit(workloadIdentity: digest("second"))
        #expect(second.generation.rawValue == 2)
        #expect(throws: ExecutionContractError.ticketWorkloadIdentityMismatch) {
            try second.validate(workloadIdentity: digest("first"))
        }
        #expect(
            try await gate.admissionDecision(for: first)
                == .suppressed(.superseded)
        )
        #expect(try await gate.admissionDecision(for: second) == .admitted)
    }

    @Test("explicit cancellation is cooperative and survives completion checks")
    func explicitCancellation() async throws {
        let gate = LatestWinsExecutionGate(sessionIdentity: try session("cancel"))
        let ticket = try await gate.submit(workloadIdentity: digest("work"))
        let first = await gate.cancelCurrent()
        let repeated = await gate.cancelCurrent()
        #expect(first == repeated)
        #expect(first?.reason == .explicitlyCancelled)
        #expect(
            try await gate.admissionDecision(for: ticket)
                == .suppressed(.explicitlyCancelled)
        )
        #expect(
            try await gate.completionDecision(for: ticket)
                == .suppressed(.explicitlyCancelled)
        )
    }

    @Test("completion is idempotent but output authorization is one shot")
    func transactionalOutput() async throws {
        let gate = LatestWinsExecutionGate(sessionIdentity: try session("output"))
        let ticket = try await gate.submit(workloadIdentity: digest("work"))
        let first = try await gate.completionDecision(for: ticket)
        let repeated = try await gate.completionDecision(for: ticket)
        #expect(first == repeated)
        guard case .completed(let permit) = first else {
            Issue.record("current work must produce a completion permit")
            return
        }
        #expect(try await gate.outputDecision(for: permit) == .authorized)
        await #expect(throws: ExecutionContractError.outputAlreadyAuthorized) {
            try await gate.outputDecision(for: permit)
        }
        #expect((await gate.snapshot()).outputAuthorized)
    }

    @Test("output is revalidated after completion and suppressed if newer work arrives")
    func staleCompletionSuppression() async throws {
        let gate = LatestWinsExecutionGate(sessionIdentity: try session("revalidate"))
        let first = try await gate.submit(workloadIdentity: digest("first"))
        let completed = try await gate.completionDecision(for: first)
        guard case .completed(let permit) = completed else {
            Issue.record("current work must complete")
            return
        }
        _ = try await gate.submit(workloadIdentity: digest("second"))
        #expect(
            try await gate.outputDecision(for: permit)
                == .suppressed(.superseded)
        )
    }

    @Test("foreign tickets and unrecorded permits are refused explicitly")
    func authorityRefusals() async throws {
        let identity = try session("shared")
        let firstGate = LatestWinsExecutionGate(sessionIdentity: identity)
        let secondGate = LatestWinsExecutionGate(sessionIdentity: identity)
        let workload = try digest("same")
        let firstTicket = try await firstGate.submit(workloadIdentity: workload)
        guard case .completed(let firstPermit) = try await firstGate.completionDecision(
            for: firstTicket
        ) else {
            Issue.record("first gate must complete")
            return
        }
        _ = try await secondGate.submit(workloadIdentity: workload)
        await #expect(throws: ExecutionContractError.completionPermitMismatch) {
            try await secondGate.outputDecision(for: firstPermit)
        }

        let foreignGate = LatestWinsExecutionGate(sessionIdentity: try session("foreign"))
        await #expect(throws: ExecutionContractError.foreignSessionTicket) {
            try await foreignGate.admissionDecision(for: firstTicket)
        }
    }

    @Test("closing a session suppresses current work and refuses new submissions")
    func closedSession() async throws {
        let gate = LatestWinsExecutionGate(sessionIdentity: try session("closed"))
        let ticket = try await gate.submit(workloadIdentity: digest("work"))
        #expect((await gate.close())?.reason == .sessionClosed)
        #expect(
            try await gate.admissionDecision(for: ticket)
                == .suppressed(.sessionClosed)
        )
        await #expect(throws: ExecutionContractError.sessionClosed) {
            try await gate.submit(workloadIdentity: digest("later"))
        }
    }

    @Test("execution refusal identities are stable and exhaustive")
    func refusalRegistry() {
        #expect(ExecutionRefusalRegistry.all.count == 7)
        #expect(ExecutionRefusalRegistry.all.first?.code == "VOX-EXE-001")
        #expect(ExecutionRefusalRegistry.all.last?.code == "VOX-EXE-007")
        #expect(Set(ExecutionRefusalRegistry.all.map(\.code)).count == 7)
    }
}
