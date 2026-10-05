// SPDX-License-Identifier: MIT
// Independent synthetic native witness. Every measured operation awaits actual positive evidence.
import AppKit
import Darwin
import Foundation
import QuartzCore
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

enum PipelineFailure: Error { case hostChanged(String), invalidReceipt, missingPositive, nonMonotonic, duplicate, unbalanced, operationFailed }
struct PipelinePositive: Codable, Sendable { let index: Int; let generation: UInt64; let instant: UInt64 }
actor PipelineObservations {
    var values: [Int: PipelinePositive] = [:]
    var duplicate = false
    var failureDescription: String?
    func failed(_ description: String) { failureDescription = description }
    func record(_ value: PipelinePositive) { if values[value.index] != nil { duplicate = true }; values[value.index] = value }
    func snapshot() throws -> [PipelinePositive] {
        if failureDescription != nil { throw PipelineFailure.operationFailed }
        if duplicate { throw PipelineFailure.duplicate }
        return values.values.sorted { $0.index < $1.index }
    }
}
struct PipelineModeRecord: Codable {
    var mode: String
    var status = "running"
    var error: String?
    var submitted = 0
    var warmupEvidence = "scheduled"
    var phaseIndex: Int?
    var phaseRequestedTime: Double?
    var phaseEntryTime: Double?
    var idleBurstCount = 0
    var hostScreenNumber = 0
    var hostMaximumFramesPerSecond = 0
    var hostMinimumRefreshInterval: Double = 0
    var hostMaximumRefreshInterval: Double = 0
    var minimumPresentationDurationNanoseconds: UInt64 = 0
    var immediateOpportunityCallback = false
    var sourcePublications: UInt64 = 0
    var recordedFrames: UInt64 = 0
    var maximumPendingPositive = 0
    var positives: [PipelinePositive] = []
    var wallMilliseconds: Double = 0
    var finalCentre: Double?
    var finalWidth: Double?
    var finalRequestIdentity: String?
    var allResultBindingsMatched = true
    var allTransientAllocationsReleased = true
    var terminalReservations = -1
    var terminalResidentBytes: UInt64 = 1
    var terminalSourceAllocations = -1
    var terminalObservers = -1
    var omittedObservers: UInt64 = 0
    var reservationBytesBalanced = false
}
struct PipelineRecord: Codable {
    var diagnosticOnly = true
    var scalarFixture = "Independent 256x256 unsigned ramp/checker field, no patient data"
    var coreSource = "local governed Core source"
    var measurement = "Actual positive drawable presentation time only; scheduled receipts are never upgraded"
    var columns = 0
    var rows = 0
    var viewWidth: Double = 0
    var viewHeight: Double = 0
    var backingScale: Double = 0
    var displaySync = true
    var drawableCount = 0
    var modes: [PipelineModeRecord] = []
    var error: String?
}

@MainActor
enum PipelinePresentationProbe {
    static func runWitness() async throws -> ProbeRecord {
        let record = try await run()
        let passed = record.modes.count == 3 && record.modes.allSatisfy { $0.status == "passed" }
        return ProbeRecord(onGlass: passed,
            presentedNanoseconds: record.modes.last?.positives.last?.instant ?? 0,
            transientAllocations: 4, transientReleases: 4,
            sourcePublications: record.modes.reduce(0) { $0 + $1.sourcePublications },
            recordedFrames: record.modes.reduce(0) { $0 + $1.recordedFrames },
            warmupEvidence: record.modes.first?.warmupEvidence ?? "unavailable", terminalReservations: record.modes.reduce(0) { $0 + $1.terminalReservations },
            terminalResidentBytes: record.modes.reduce(0) { $0 + $1.terminalResidentBytes },
            terminalSourceAllocations: record.modes.reduce(0) { $0 + $1.terminalSourceAllocations }, pipeline: record)
    }

    static func opaque(_ suffix: String) throws -> VoxeliaOpaqueIdentity {
        try .init(domain: .init("voxelia.diagnostic.bounded-presentation.\(suffix).v1"), canonicalPayload: [1])
    }
    static func request(_ field: ScalarImageField, columns: Int, rows: Int, index: Int) throws -> ScalarRasterRenderRequest {
        let centre = 127.5 + 20 * sin(Double(index) / 7)
        let width = 255 + 40 * cos(Double(index) / 9)
        return try ScalarPlaneRenderRequest(sampling: .init(field: field,
            grid: .init(frame: .init(origin: .init(x: 0, y: 0, z: 0), xAxis: .init(x: 1, y: 0, z: 0),
                yAxis: .init(x: 0, y: 1, z: 0), zAxis: .init(x: 0, y: 0, z: 1)),
                columns: columns, rows: rows, columnSpacing: 255 / Double(columns - 1), rowSpacing: 255 / Double(rows - 1)),
            depth: .init(firstOffset: 0, lastOffset: 0, sampleCount: 1), interpolation: .nearest,
            values: .stored, reduction: .mean),
            displayMapping: .window(.init(centre: centre, width: width, function: .linearExact)),
            mappingColorEncoding: .iecSRGB, coverage: .includedOpaque,
            background: .init(red: 0, green: 0, blue: 0, opacity: 1),
            outputProfile: .displayPremultipliedRGBA8, outputIntent: .presentationOnly).rasterRequest
    }
    static func requireHost(_ window: NSWindow) throws {
        guard window.isVisible, window.occlusionState.contains(.visible), window.isKeyWindow,
              NSApplication.shared.isActive else {
            let front = NSWorkspace.shared.frontmostApplication
            throw PipelineFailure.hostChanged("visible=\(window.isVisible), occlusionVisible=\(window.occlusionState.contains(.visible)), key=\(window.isKeyWindow), active=\(NSApplication.shared.isActive), front=\(front?.bundleIdentifier ?? "unknown"), frontPID=\(front?.processIdentifier ?? 0), hostTime=\(CACurrentMediaTime())")
        }
    }
    static func run() async throws -> PipelineRecord {
        var record = PipelineRecord()
        guard let screen = NSScreen.main else { throw PipelineFailure.hostChanged("no screen") }
        let size = CGSize(width: min(1200, screen.visibleFrame.width - 100), height: min(700, screen.visibleFrame.height - 120))
        let window = NSWindow(contentRect: .init(x: screen.visibleFrame.midX - size.width / 2,
            y: screen.visibleFrame.midY - size.height / 2, width: size.width, height: size.height),
            styleMask: [.titled], backing: .buffered, defer: false, screen: screen)
        window.title = "Core actual-presentation diagnostic — isolated synthetic data"
        window.level = .floating; window.animationBehavior = .none; window.isReleasedWhenClosed = false
        let view = NSView(frame: .init(origin: .zero, size: size)); view.wantsLayer = true
        let layer = CAMetalLayer(); view.layer?.addSublayer(layer); layer.frame = view.bounds
        layer.contentsScale = window.backingScaleFactor; layer.displaySyncEnabled = true
        window.contentView = view; window.makeKeyAndOrderFront(nil); window.orderFrontRegardless()
        window.displayIfNeeded(); CATransaction.flush()
        defer { window.orderOut(nil); window.close() }
        record.viewWidth = size.width; record.viewHeight = size.height; record.backingScale = window.backingScaleFactor
        record.columns = Int(size.width * window.backingScaleFactor); record.rows = Int(size.height * window.backingScaleFactor)
        record.drawableCount = layer.maximumDrawableCount
        try await Task.sleep(for: .milliseconds(300)); try requireHost(window)
        let dimensions = try VolumeDimensions(x: 256, y: 256, z: 1)
        var bytes: [UInt8] = []
        for offset in 0..<dimensions.voxelCount {
            let x = offset % 256
            let stripe = (offset / 256) / 16
            bytes.append(UInt8((x + stripe * 9) % 256))
        }
        let volume = try NativeScalarVolume(storage: .init(copying: bytes, budget: .init(maximumBytes: bytes.count)),
            layout: .init(dimensions: dimensions, encoding: .unsignedInteger8, components: [.scalar]),
            byteOrder: .littleEndian, significantBits: .fullWidth(for: .unsignedInteger8), calibration: .identity,
            polarity: .lowValuesDark, geometry: .init(dimensions: dimensions, origin: .init(x: 0, y: 0, z: 0),
                xDirection: .init(x: 1, y: 0, z: 0), yDirection: .init(x: 0, y: 1, z: 0),
                zDirection: .init(x: 0, y: 0, z: 1), spacing: .init(x: 1, y: 1, z: 1), requiring: .rightHanded),
            sourceIdentity: opaque("source"))
        let field = try ScalarImageField(sourceVolume: volume)
        for mode in ["serial-positive", "bounded2-positive", "serial-positive-confirm"] {
            record.modes.append(try await runMode(mode, window: window, layer: layer, field: field,
                columns: record.columns, rows: record.rows))
        }
        return record
    }
    static func runMode(_ mode: String, window: NSWindow, layer: CAMetalLayer, field: ScalarImageField,
                        columns: Int, rows: Int) async throws -> PipelineModeRecord {
        var record = PipelineModeRecord(mode: mode)
        let bounded = mode == "bounded2-positive"
        let collector = PipelineObservations()
        let phase = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--pipeline-phase=") }
            .flatMap { Int($0.dropFirst("--pipeline-phase=".count)) }
        if let phase, !(0...3).contains(phase) { throw PipelineFailure.invalidReceipt }
        let idleBursts = ProcessInfo.processInfo.arguments.contains("--pipeline-idle-bursts")
        record.phaseIndex = phase
        record.warmupEvidence = phase == nil ? "scheduled" : "onGlass"
        record.idleBurstCount = idleBursts ? 4 : 0
        let executor = try MetalVolumeExecutor()
        let ledger = try BoundedResourceLedger(ledgerIdentity: .init(opaqueIdentity: opaque("ledger")),
            budget: .init(maximumResidentBytes: 512 * 1024 * 1024, allocationGranularityBytes: 16 * 1024))
        let residency = try await executor.makeVolumeResidency(identity: .init(opaqueIdentity: opaque("residency")), ledger: ledger)
        let session = try ExecutionSessionIdentity(opaqueIdentity: opaque("session"))
        let gate = LatestWinsExecutionGate(sessionIdentity: session)
        let surface = try RenderPresentationSurfaceIdentity(opaqueIdentity: opaque("surface"))
        let authority = try RenderPresentationAuthority(authorityIdentity: .init(opaqueIdentity: opaque("authority")),
            surfaceIdentity: surface, sessionIdentity: session, capacity: 128, maximumInFlightPresentations: bounded ? 2 : 1)
        guard let screen = window.screen, screen.maximumRefreshInterval.isFinite,
              screen.minimumRefreshInterval.isFinite, screen.minimumRefreshInterval > 0,
              screen.maximumRefreshInterval >= screen.minimumRefreshInterval,
              screen.maximumFramesPerSecond > 0,
              let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            throw PipelineFailure.hostChanged("host cadence unavailable")
        }
        // NSScreen can truncate 1/60 to 0.016666666. Retain the larger actual
        // host interval or nominal period before rounding upward; one ns below
        // that display boundary can permit the compositor to omit an older frame.
        let hostInterval = max(screen.maximumRefreshInterval, 1 / Double(screen.maximumFramesPerSecond))
        let durationNanoseconds = (hostInterval * 1_000_000_000).rounded(.up)
        guard durationNanoseconds.isFinite, durationNanoseconds > 0,
              durationNanoseconds < Double(UInt64.max) else {
            throw PipelineFailure.hostChanged("host cadence cannot be represented")
        }
        let minimumDuration = try RenderPolicyDuration(nanoseconds: UInt64(durationNanoseconds))
        record.hostScreenNumber = screenNumber.intValue
        record.hostMaximumFramesPerSecond = screen.maximumFramesPerSecond
        record.hostMinimumRefreshInterval = screen.minimumRefreshInterval
        record.hostMaximumRefreshInterval = screen.maximumRefreshInterval
        record.minimumPresentationDurationNanoseconds = bounded ? minimumDuration.nanoseconds : 0
        record.immediateOpportunityCallback = bounded
        func requireModeHost() throws {
            try requireHost(window)
            guard window.screen === screen, screen.maximumFramesPerSecond == record.hostMaximumFramesPerSecond,
                  screen.minimumRefreshInterval == record.hostMinimumRefreshInterval,
                  screen.maximumRefreshInterval == record.hostMaximumRefreshInterval else {
                throw PipelineFailure.hostChanged("screen cadence changed")
            }
        }
        // An immediate opportunity must never shortcut the paced actual wait.
        let earlyOpportunity: (@MainActor @Sendable () async throws -> Void)?
        if bounded { earlyOpportunity = { @MainActor @Sendable in } }
        else { earlyOpportunity = nil }
        let target = try MetalLayerPresentationTarget(layer: layer, surfaceIdentity: surface,
            viewport: .init(columns: columns, rows: rows), initialPresentationOpportunity: earlyOpportunity,
            maximumInFlightPresentations: bounded ? 2 : 1,
            minimumPresentationDuration: bounded ? minimumDuration : nil)
        var tasks: [Task<Void, Never>] = []
        let start = CACurrentMediaTime()
        do {
            let resident = try await residency.publishScalarFieldFloat32(field, values: .stored)
            // Warmup is excluded from measured coverage. Phase controls require
            // an exact actual anchor; the following genuine idle resets priming.
            let warmup = try request(field, columns: columns, rows: rows, index: -1)
            let warmupTicket = try await gate.submit(workloadIdentity: warmup.contentIdentity)
            let warmupDecision = try await executor.executeResidentScalarRasterPresentationFloat32(
                scheduled: .init(ticket: warmupTicket, request: warmup), residentField: resident, residency: residency,
                maximumSampleCount: UInt64(columns * rows), executionGate: gate, presentationAuthority: authority,
                target: target, ledger: ledger, reservationIdentity: .init(opaqueIdentity: opaque("warmup")),
                evidence: phase == nil ? .scheduled : .onGlass)
            try await Task.sleep(for: .milliseconds(300)); try requireModeHost()
            if let phase {
                guard case .presented(let warmupResult) = warmupDecision,
                      warmupResult.presented.evidence == .onGlass else { throw PipelineFailure.missingPositive }
                let anchor = Double(warmupResult.presented.presentedInstant.nanoseconds) / 1_000_000_000
                let now = CACurrentMediaTime()
                let nextCycle = ceil((now - anchor) / hostInterval)
                let desired = anchor + (nextCycle + Double(phase) / 4) * hostInterval
                record.phaseRequestedTime = desired
                if desired > now { try await Task.sleep(for: .seconds(desired - now)) }
                record.phaseEntryTime = CACurrentMediaTime()
            }
            let measuredStart = CACurrentMediaTime()
            var pendingSince: [Int: Double] = [:]
            let count = 48
            for index in 0..<count {
                if idleBursts && index > 0 && index.isMultiple(of: 12) {
                    let drainDeadline = CACurrentMediaTime() + 2.2
                    while try await collector.snapshot().count < index {
                        try requireModeHost()
                        if CACurrentMediaTime() > drainDeadline { throw PipelineFailure.missingPositive }
                        try await Task.sleep(for: .milliseconds(2))
                    }
                    for task in tasks { await task.value }
                    pendingSince.removeAll()
                    try await Task.sleep(for: .milliseconds(300))
                }
                while true {
                    try requireModeHost()
                    let positives = try await collector.snapshot()
                    for p in positives { pendingSince.removeValue(forKey: p.index) }
                    if let oldest = pendingSince.values.min(), CACurrentMediaTime() - oldest > 2.2 { throw PipelineFailure.missingPositive }
                    if pendingSince.count < (bounded ? 2 : 1) { break }
                    try await Task.sleep(for: .milliseconds(2))
                }
                let frame = try request(field, columns: columns, rows: rows, index: index)
                let ticket = try await gate.submit(workloadIdentity: frame.contentIdentity)
                let generation = ticket.generation.rawValue
                pendingSince[index] = CACurrentMediaTime()
                record.maximumPendingPositive = max(record.maximumPendingPositive, pendingSince.count)
                let operation = Task { @MainActor in
                    do {
                        let decision = try await executor.executeResidentScalarRasterPresentationFloat32(
                            scheduled: .init(ticket: ticket, request: frame), residentField: resident, residency: residency,
                            maximumSampleCount: UInt64(columns * rows), executionGate: gate, presentationAuthority: authority,
                            target: target, ledger: ledger, reservationIdentity: .init(opaqueIdentity: opaque("frame-\(index)")),
                            evidence: .onGlass)
                        guard case .presented(let result) = decision,
                            result.presented.evidence == .onGlass,
                            result.result.requestIdentity == frame.contentIdentity,
                            result.result.samplingIdentity == frame.sampling.contentIdentity,
                            result.result.sourceFieldIdentity == field.fieldIdentity,
                            result.transientPhysicalAllocationCount == 4,
                            result.transientPhysicalReleaseCount == 4 else { throw PipelineFailure.invalidReceipt }
                        await collector.record(.init(index: index, generation: generation,
                            instant: result.presented.presentedInstant.nanoseconds))
                    } catch { await collector.failed(String(describing: error)) }
                }
                tasks.append(operation)
                record.submitted += 1
                // Wait until this request is physically admitted or already positive
                // before issuing a newer latest-wins request. With two pending frames,
                // this also waits for the older permit to leave the ordered prefix.
                let admissionDeadline = CACurrentMediaTime() + 2.2
                while true {
                    _ = try await collector.snapshot()
                    let state = await authority.snapshot()
                    if state.committedGeneration == ticket.generation ||
                        state.retainedObservations.contains(where: { $0.generation == ticket.generation }) { break }
                    if CACurrentMediaTime() > admissionDeadline { throw PipelineFailure.missingPositive }
                    try await Task.sleep(for: .milliseconds(1))
                }
                if index == count - 1 {
                    record.finalCentre = 127.5 + 20 * sin(Double(index) / 7)
                    record.finalWidth = 255 + 40 * cos(Double(index) / 9)
                    record.finalRequestIdentity = frame.contentIdentity.hex
                }
            }
            let deadline = CACurrentMediaTime() + 2.2
            while try await collector.snapshot().count < count {
                try requireModeHost()
                if CACurrentMediaTime() > deadline { throw PipelineFailure.missingPositive }
                try await Task.sleep(for: .milliseconds(2))
            }
            record.positives = try await collector.snapshot()
            guard record.positives.count == count, record.positives.last?.index == count - 1,
                  record.positives.allSatisfy({ $0.instant > 0 }) else { throw PipelineFailure.missingPositive }
            for (previous, next) in zip(record.positives, record.positives.dropFirst()) {
                guard previous.index + 1 == next.index, previous.generation < next.generation,
                      previous.instant < next.instant else { throw PipelineFailure.nonMonotonic }
            }
            record.wallMilliseconds = (CACurrentMediaTime() - measuredStart) * 1000
            record.status = "passed"
        } catch {
            record.status = "failed"; record.error = await collector.failureDescription ?? String(describing: error)
            record.positives = (try? await collector.snapshot()) ?? []
            record.wallMilliseconds = (CACurrentMediaTime() - start) * 1000
        }
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
        _ = await gate.close(); target.invalidate()
        await executor.drainPresentationObservations(for: session)
        do { try await residency.close() } catch { record.status = "failed"; record.error = "drain: \(error)" }
        let resources = await ledger.snapshot(); let retained = await residency.snapshot()
        let observers = await executor.presentationObservationSnapshot(for: session)
        record.sourcePublications = retained.lifetimePublicationCount
        record.recordedFrames = await authority.snapshot().recordedTotal
        record.terminalReservations = resources.activeReservationCount
        record.terminalResidentBytes = resources.residentBytes
        record.terminalSourceAllocations = retained.livePhysicalAllocationCount
        record.terminalObservers = observers.activeCount; record.omittedObservers = observers.omittedTotal
        record.reservationBytesBalanced = resources.cumulativeReservedBytes == resources.cumulativeReleasedBytes
        if record.terminalReservations != 0 || record.terminalResidentBytes != 0 || record.terminalSourceAllocations != 0
            || record.terminalObservers != 0 || record.omittedObservers != 0 || !record.reservationBytesBalanced {
            record.status = "failed"; record.error = "unbalanced terminal resources"
        }
        return record
    }
}
