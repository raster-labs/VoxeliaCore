// SPDX-License-Identifier: MIT

import Foundation
import Testing
import VoxeliaSpatial

@Suite("Bounded planar patch intersection")
struct PlanarPatchIntersectionTests {
    private let limits = try! PlanarPatchIntersectionLimits(
        minimumSineAngle: 0.02, minimumSegmentLength: 1e-9, boundaryTolerance: 1e-10)

    @Test("both rectangles bound a segment in their own local coordinates")
    func rectangularClipping() throws {
        let target = try patch(origin: .init(x: 0, y: 0, z: 0), width: 4, height: 10)
        let source = try patch(origin: .init(x: -2, y: 3, z: -2), width: 8, height: 4, vertical: true)
        guard case .segment(let line) = try PlanarPatchIntersection.evaluate(
            source: source, target: target, limits: limits) else { Issue.record("Missing bounded segment"); return }
        #expect(line.targetStart == (try .init(x: 0, y: 3)))
        #expect(line.targetEnd == (try .init(x: 4, y: 3)))
        #expect(line.sourceStart == (try .init(x: 2, y: 2)))
        #expect(line.sourceEnd == (try .init(x: 6, y: 2)))
        #expect(try PlanarPatchIntersection.evaluate(source: source, target: target, limits: limits)
            == PlanarPatchIntersection.evaluate(source: source, target: target, limits: limits))
    }

    @Test("translation and reversed target axes preserve the physical segment")
    func transformedFrames() throws {
        let target = try patch(origin: .init(x: 110, y: 200, z: 300), width: 10, height: 10, reversed: true)
        let source = try patch(origin: .init(x: 102, y: 203, z: 298), width: 4, height: 4, vertical: true)
        guard case .segment(let line) = try PlanarPatchIntersection.evaluate(
            source: source, target: target, limits: limits) else { Issue.record("Missing reflected segment"); return }
        #expect(line.targetStart == (try .init(x: 4, y: 3)))
        #expect(line.targetEnd == (try .init(x: 8, y: 3)))
        #expect(line.sourceStart == (try .init(x: 4, y: 2)))
        #expect(line.sourceEnd == (try .init(x: 0, y: 2)))
    }

    @Test("source miss, target miss and point contact produce no segment")
    func boundedMisses() throws {
        let target = try patch(origin: .init(x: 0, y: 0, z: 0), width: 4, height: 4)
        for origin in [try FinitePoint3D(x: 0, y: 2, z: 1),
                       try FinitePoint3D(x: 0, y: 5, z: -1),
                       try FinitePoint3D(x: 4, y: 2, z: -1)] {
            let source = try patch(origin: origin, width: 4, height: 4, vertical: true)
            #expect(try PlanarPatchIntersection.evaluate(source: source, target: target, limits: limits) == .disjoint)
        }
    }

    @Test("explicit angular and minimum-length limits decide stability")
    func callerLimits() throws {
        let target = try patch(origin: .init(x: 0, y: 0, z: 0), width: 4, height: 4)
        #expect(try PlanarPatchIntersection.evaluate(source: target, target: target, limits: limits) == .parallel)
        for angle in [0.01, 0.03] {
            let frame = try CartesianFrame3D(origin: .init(x: 0, y: 0, z: 0),
                xAxis: .init(x: 1, y: 0, z: 0),
                yAxis: .init(x: 0, y: cos(angle), z: sin(angle)),
                zAxis: .init(x: 0, y: -sin(angle), z: cos(angle)))
            let source = try PlanarPatch3D(frame: frame, width: 4, height: 4)
            let outcome = try PlanarPatchIntersection.evaluate(source: source, target: target, limits: limits)
            if angle < 0.02 { #expect(outcome == .parallel) } else {
                guard case .segment = outcome else { Issue.record("Stable edge intersection missing"); return }
                let lengthLimit = try PlanarPatchIntersectionLimits(
                    minimumSineAngle: 0.02, minimumSegmentLength: 4, boundaryTolerance: 1e-10)
                #expect(try PlanarPatchIntersection.evaluate(
                    source: source, target: target, limits: lengthLimit) == .disjoint)
            }
        }
    }

    @Test("oblique clipping and source-target reversal identify the same segment")
    func obliqueReciprocity() throws {
        let target = try patch(origin: .init(x: 0, y: 0, z: 0), width: 4, height: 4)
        let source = try PlanarPatch3D(frame: CartesianFrame3D(origin: .init(x: -3, y: -4, z: -2),
            xAxis: .init(x: 0.6, y: 0.8, z: 0), yAxis: .init(x: 0, y: 0, z: 1),
            zAxis: .init(x: 0.8, y: -0.6, z: 0)), width: 10, height: 4)
        guard case .segment(let forward) = try PlanarPatchIntersection.evaluate(
            source: source, target: target, limits: limits),
              case .segment(let reverse) = try PlanarPatchIntersection.evaluate(
                source: target, target: source, limits: limits) else {
            Issue.record("Missing oblique segment"); return
        }
        expect(forward.targetStart, x: 0, y: 0)
        expect(forward.targetEnd, x: 3, y: 4)
        expect(forward.sourceStart, x: 5, y: 2)
        expect(forward.sourceEnd, x: 10, y: 2)
        expect(reverse.sourceStart, x: 0, y: 0)
        expect(reverse.sourceEnd, x: 3, y: 4)
        expect(reverse.targetStart, x: 5, y: 2)
        expect(reverse.targetEnd, x: 10, y: 2)
    }

    private func expect(_ point: FinitePoint2D, x: Double, y: Double) {
        #expect(abs(point.x - x) < 1e-10 && abs(point.y - y) < 1e-10)
    }

    @Test("invalid bounds and arithmetic overflow are explicit refusals")
    func refusals() throws {
        let target = try patch(origin: .init(x: 0, y: 0, z: 0), width: 4, height: 4)
        for width in [0, -1, Double.infinity, Double.nan] {
            #expect(throws: PlanarPatchIntersectionError.invalidExtent) {
                try PlanarPatch3D(frame: target.frame, width: width, height: 1)
            }
        }
        #expect(throws: PlanarPatchIntersectionError.invalidLimits) {
            try PlanarPatchIntersectionLimits(minimumSineAngle: 0, minimumSegmentLength: 0, boundaryTolerance: 0)
        }
        let high = try patch(origin: .init(x: Double.greatestFiniteMagnitude, y: 0, z: 0), width: 4, height: 4)
        let low = try patch(origin: .init(x: -Double.greatestFiniteMagnitude, y: 0, z: 0),
                            width: 4, height: 4, vertical: true)
        #expect(throws: (any Error).self) {
            try PlanarPatchIntersection.evaluate(source: low, target: high, limits: limits)
        }
    }

    private func patch(origin: FinitePoint3D, width: Double, height: Double,
                       vertical: Bool = false, reversed: Bool = false) throws -> PlanarPatch3D {
        try PlanarPatch3D(frame: CartesianFrame3D(origin: origin,
            xAxis: .init(x: reversed ? -1 : 1, y: 0, z: 0),
            yAxis: .init(x: 0, y: vertical ? 0 : 1, z: vertical ? 1 : 0),
            zAxis: .init(x: 0, y: vertical ? -1 : 0, z: vertical ? 0 : 1)), width: width, height: height)
    }
}
