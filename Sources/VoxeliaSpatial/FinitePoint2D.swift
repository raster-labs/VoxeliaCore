// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

/// A finite position in an explicitly chosen two-dimensional coordinate space.
public struct FinitePoint2D: Hashable, Sendable {
    public static let zero = FinitePoint2D(uncheckedX: 0, y: 0)

    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) throws {
        self.x = try canonicalFinite(x, field: .pointX)
        self.y = try canonicalFinite(y, field: .pointY)
    }

    private init(uncheckedX x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}
