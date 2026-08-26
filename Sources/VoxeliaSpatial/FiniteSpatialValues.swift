// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

public struct FinitePoint3D: Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) throws {
        self.x = try canonicalFinite(x, field: .pointX)
        self.y = try canonicalFinite(y, field: .pointY)
        self.z = try canonicalFinite(z, field: .pointZ)
    }

    public func adding(_ vector: FiniteVector3D) throws -> FinitePoint3D {
        try FinitePoint3D(x: x + vector.x, y: y + vector.y, z: z + vector.z)
    }

    public func displacement(to other: FinitePoint3D) throws -> FiniteVector3D {
        try FiniteVector3D(x: other.x - x, y: other.y - y, z: other.z - z)
    }
}

public struct FiniteVector3D: Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) throws {
        self.x = try canonicalFinite(x, field: .vectorX)
        self.y = try canonicalFinite(y, field: .vectorY)
        self.z = try canonicalFinite(z, field: .vectorZ)
    }

    init(uncheckedX x: Double, y: Double, z: Double) {
        self.x = x == 0 ? 0 : x
        self.y = y == 0 ? 0 : y
        self.z = z == 0 ? 0 : z
    }

    public func dot(_ other: FiniteVector3D) throws -> Double {
        let value = x * other.x + y * other.y + z * other.z
        return try canonicalFinite(value, field: .transformedDirection)
    }

    public func cross(_ other: FiniteVector3D) throws -> FiniteVector3D {
        try FiniteVector3D(
            x: y * other.z - z * other.y,
            y: z * other.x - x * other.z,
            z: x * other.y - y * other.x
        )
    }

    public func scaled(by factor: Double) throws -> FiniteVector3D {
        let finiteFactor = try canonicalFinite(factor, field: .transformedDirection)
        return try FiniteVector3D(
            x: x * finiteFactor,
            y: y * finiteFactor,
            z: z * finiteFactor
        )
    }

    public func magnitude() throws -> Double {
        let scale = max(abs(x), max(abs(y), abs(z)))
        guard scale > 0 else { return 0 }
        let nx = x / scale
        let ny = y / scale
        let nz = z / scale
        return try canonicalFinite(
            scale * (nx * nx + ny * ny + nz * nz).squareRoot(),
            field: .transformedDirection
        )
    }

    public func normalized() throws -> UnitVector3D {
        let scale = max(abs(x), max(abs(y), abs(z)))
        guard scale > 0 else { throw SpatialContractError.zeroLengthVector }
        let nx = x / scale
        let ny = y / scale
        let nz = z / scale
        let normalizedScale = (nx * nx + ny * ny + nz * nz).squareRoot()
        guard normalizedScale.isFinite, normalizedScale > 0 else {
            throw SpatialContractError.zeroLengthVector
        }
        return UnitVector3D(
            uncheckedX: nx / normalizedScale,
            y: ny / normalizedScale,
            z: nz / normalizedScale
        )
    }
}

public struct UnitVector3D: Hashable, Sendable {
    public static let validationTolerance = 1e-12

    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) throws {
        let vector = try FiniteVector3D(x: x, y: y, z: z)
        let scale = max(abs(vector.x), max(abs(vector.y), abs(vector.z)))
        guard scale > 0 else { throw SpatialContractError.zeroLengthVector }
        let nx = vector.x / scale
        let ny = vector.y / scale
        let nz = vector.z / scale
        let length = scale * (nx * nx + ny * ny + nz * nz).squareRoot()
        guard length.isFinite, abs(length - 1) <= Self.validationTolerance else {
            throw SpatialContractError.nonUnitVector
        }
        self.x = vector.x
        self.y = vector.y
        self.z = vector.z
    }

    init(uncheckedX x: Double, y: Double, z: Double) {
        self.x = x == 0 ? 0 : x
        self.y = y == 0 ? 0 : y
        self.z = z == 0 ? 0 : z
    }

    public var vector: FiniteVector3D {
        FiniteVector3D(uncheckedX: x, y: y, z: z)
    }
}
