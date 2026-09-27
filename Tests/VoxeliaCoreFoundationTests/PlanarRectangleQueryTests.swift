// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif
import Testing
import VoxeliaSpatial

struct PlanarRectangleQueryTests {
    @Test("point, crossing, parallel, boundary and reversed rectangle queries")
    func segments() throws {
        for reverse in [false, true] {
            let low = try FinitePoint2D(x: -1, y: -1), high = try FinitePoint2D(x: 1, y: 1)
            let query = try PlanarRectangleQuery(first: reverse ? high : low, second: reverse ? low : high)
            for (path, expected) in [
                ([(0.0, 0.0)], true), ([(1.0, 1.0)], true), ([(2.0, 0.0)], false),
                ([(-3.0, 0.0), (3.0, 0.0)], true), ([(-3.0, 2.0), (3.0, 2.0)], false),
                ([(-3.0, -3.0), (-1.0, -1.0)], true),
                ([(2.0, -3.0), (2.0, 3.0)], false), ([(1.0, -3.0), (1.0, 3.0)], true)
            ] {
                let points = try path.map { try FinitePoint2D(x: $0.0, y: $0.1) }
                #expect(try query.intersects(points, closed: false, maximumPointCount: 2) == expected)
                #expect(try query.intersects(points.reversed(), closed: false, maximumPointCount: 2) == expected)
            }
            #expect(try query.intersects([], closed: false, maximumPointCount: 1) == false)
        }
    }

    @Test("closed fill catches enclosed query; open paths do not invent closure")
    func fill() throws {
        let query = try PlanarRectangleQuery(first: .init(x: -0.5, y: -0.5), second: .init(x: 0.5, y: 0.5))
        let square = try [(-2.0, -2.0), (2.0, -2.0), (2.0, 2.0), (-2.0, 2.0)].map {
            try FinitePoint2D(x: $0.0, y: $0.1)
        }
        #expect(try query.intersects(square, closed: true, maximumPointCount: 4))
        #expect(try query.intersects(square.reversed(), closed: true, maximumPointCount: 4))
        #expect(try query.intersects(square, closed: false, maximumPointCount: 4) == false)
        let outside = try PlanarRectangleQuery(first: .init(x: 3, y: 3), second: .init(x: 4, y: 4))
        #expect(try outside.intersects(square, closed: true, maximumPointCount: 4) == false)
    }

    @Test("degenerate point and line queries retain inclusive boundary semantics")
    func degenerate() throws {
        let line = try [FinitePoint2D(x: -2, y: 0), FinitePoint2D(x: 2, y: 0)]
        let point = try PlanarRectangleQuery(first: .zero, second: .zero)
        #expect(try point.intersects(line, closed: false, maximumPointCount: 2))
        let vertical = try PlanarRectangleQuery(first: .init(x: 0, y: -1), second: .init(x: 0, y: 1))
        #expect(try vertical.intersects(line, closed: false, maximumPointCount: 2))
    }

    @Test("even-odd fill handles self intersections and repeated traversals")
    func evenOdd() throws {
        let bow = try [(-2.0, -2.0), (2.0, 2.0), (-2.0, 2.0), (2.0, -2.0)].map {
            try FinitePoint2D(x: $0.0, y: $0.1)
        }
        for reflected in [false, true] {
            func transform(_ point: FinitePoint2D) throws -> FinitePoint2D {
                try .init(x: (reflected ? -2 : 2) * point.x + 17, y: 3 * point.y - 23)
            }
            let path = try bow.map(transform)
            for (x, y, expected) in [(0.0, 1.5, true), (1.5, 0.0, false), (0.0, 0.0, true)] {
                let point = try transform(.init(x: x, y: y))
                let query = try PlanarRectangleQuery(first: point, second: point)
                #expect(try query.intersects(path, closed: true, maximumPointCount: 4) == expected)
            }
        }
        let square = try [(-2.0, -2.0), (2.0, -2.0), (2.0, 2.0), (-2.0, 2.0)].map {
            try FinitePoint2D(x: $0.0, y: $0.1)
        }
        let centre = try PlanarRectangleQuery(first: .zero, second: .zero)
        #expect(try centre.intersects(square + square, closed: true, maximumPointCount: 8) == false)
    }

    @Test("limits precede early hits and extreme arithmetic refuses")
    func refusals() throws {
        let query = try PlanarRectangleQuery(first: .zero, second: .init(x: 1, y: 1))
        #expect(throws: PlanarRectangleQueryError.pointLimitExceeded) {
            try query.intersects([.zero, .zero], closed: false, maximumPointCount: 1)
        }
        #expect(throws: PlanarRectangleQueryError.invalidParameters) {
            try query.intersects([.zero], closed: false, maximumPointCount: 0)
        }
        #expect(throws: PlanarRectangleQueryError.invalidParameters) {
            try query.intersects([.zero], closed: true, maximumPointCount: 3)
        }
        let extreme = try [FinitePoint2D(x: -Double.greatestFiniteMagnitude, y: 0),
            FinitePoint2D(x: Double.greatestFiniteMagnitude, y: 0)]
        #expect(throws: PlanarRectangleQueryError.arithmeticUnavailable) {
            try query.intersects(extreme, closed: false, maximumPointCount: 2)
        }
    }

    @Test("cancelled query refuses even an immediate contained point")
    func cancellation() async throws {
        let query = try PlanarRectangleQuery(first: .zero, second: .zero)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try query.intersects([.zero], closed: false, maximumPointCount: 1)
        }
        do { _ = try await task.value; Issue.record("cancelled query returned membership") }
        catch is CancellationError { }
    }
}
