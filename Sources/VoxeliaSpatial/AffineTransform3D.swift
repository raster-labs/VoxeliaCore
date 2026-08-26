// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaSpatial supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaSpatial requires Apple Silicon ARM64.")
#endif

public struct AffineTransform3D: Hashable, Sendable {
    public static let maximumLinearConditionNumber = 1e10

    public static let identity = AffineTransform3D(uncheckedRowMajor: [
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    ])

    public let rowMajor: [Double]

    public init(rowMajor: [Double]) throws {
        guard rowMajor.count == 16 else {
            throw SpatialContractError.invalidElementCount(
                expected: 16, actual: rowMajor.count)
        }
        var canonical = [Double]()
        canonical.reserveCapacity(16)
        for value in rowMajor {
            canonical.append(try canonicalFinite(value, field: .matrix))
        }
        guard canonical[12] == 0,
              canonical[13] == 0,
              canonical[14] == 0,
              canonical[15] == 1 else {
            throw SpatialContractError.nonAffineTransform
        }
        _ = try Self.validatedInverse(of: canonical)
        self.rowMajor = canonical
    }

    private init(uncheckedRowMajor: [Double]) {
        self.rowMajor = uncheckedRowMajor
    }

    public func element(row: Int, column: Int) -> Double? {
        guard (0..<4).contains(row), (0..<4).contains(column) else { return nil }
        return rowMajor[row * 4 + column]
    }

    public func transform(_ point: FinitePoint3D) throws -> FinitePoint3D {
        let x = try canonicalFinite(
            at(0, 0) * point.x + at(0, 1) * point.y + at(0, 2) * point.z + at(0, 3),
            field: .transformedPoint
        )
        let y = try canonicalFinite(
            at(1, 0) * point.x + at(1, 1) * point.y + at(1, 2) * point.z + at(1, 3),
            field: .transformedPoint
        )
        let z = try canonicalFinite(
            at(2, 0) * point.x + at(2, 1) * point.y + at(2, 2) * point.z + at(2, 3),
            field: .transformedPoint
        )
        return try FinitePoint3D(
            x: x,
            y: y,
            z: z
        )
    }

    public func transform(_ vector: FiniteVector3D) throws -> FiniteVector3D {
        let x = try canonicalFinite(
            at(0, 0) * vector.x + at(0, 1) * vector.y + at(0, 2) * vector.z,
            field: .transformedDirection
        )
        let y = try canonicalFinite(
            at(1, 0) * vector.x + at(1, 1) * vector.y + at(1, 2) * vector.z,
            field: .transformedDirection
        )
        let z = try canonicalFinite(
            at(2, 0) * vector.x + at(2, 1) * vector.y + at(2, 2) * vector.z,
            field: .transformedDirection
        )
        return try FiniteVector3D(
            x: x,
            y: y,
            z: z
        )
    }

    public func inverted() throws -> AffineTransform3D {
        AffineTransform3D(uncheckedRowMajor: try Self.validatedInverse(of: rowMajor))
    }

    public func concatenating(_ right: AffineTransform3D) throws -> AffineTransform3D {
        var product = [Double](repeating: 0, count: 16)
        for row in 0..<4 {
            for column in 0..<4 {
                var value = 0.0
                for inner in 0..<4 {
                    value += at(row, inner) * right.at(inner, column)
                }
                product[row * 4 + column] = value
            }
        }
        return try AffineTransform3D(rowMajor: product)
    }

    private func at(_ row: Int, _ column: Int) -> Double {
        rowMajor[row * 4 + column]
    }

    private static func validatedInverse(of matrix: [Double]) throws -> [Double] {
        let linear = [
            matrix[0], matrix[1], matrix[2],
            matrix[4], matrix[5], matrix[6],
            matrix[8], matrix[9], matrix[10],
        ]
        let scale = linear.map(abs).max() ?? 0
        guard scale > 0, scale.isFinite else {
            throw SpatialContractError.singularTransform
        }
        let normalized = linear.map { $0 / scale }
        let determinant = determinant3x3(normalized)
        guard determinant.isFinite, determinant != 0 else {
            throw SpatialContractError.singularTransform
        }
        let normalizedInverse = inverse3x3(normalized, determinant: determinant)
        guard normalizedInverse.allSatisfy(\.isFinite) else {
            throw SpatialContractError.singularTransform
        }
        let condition = infinityNorm3x3(normalized) * infinityNorm3x3(normalizedInverse)
        guard condition.isFinite, condition <= maximumLinearConditionNumber else {
            throw SpatialContractError.illConditionedTransform
        }
        let tolerance = max(1e-12, 128 * Double.ulpOfOne * condition)
        guard inverseResidual(normalized, normalizedInverse) <= tolerance,
              inverseResidual(normalizedInverse, normalized) <= tolerance else {
            throw SpatialContractError.inverseResidualExceeded
        }
        let inverseLinear = normalizedInverse.map { $0 / scale }
        guard inverseLinear.allSatisfy(\.isFinite) else {
            throw SpatialContractError.singularTransform
        }
        let translation = [matrix[3], matrix[7], matrix[11]]
        let inverseTranslation = (0..<3).map { row in
            -(inverseLinear[row * 3] * translation[0]
                + inverseLinear[row * 3 + 1] * translation[1]
                + inverseLinear[row * 3 + 2] * translation[2])
        }
        guard inverseTranslation.allSatisfy(\.isFinite) else {
            throw SpatialContractError.inverseResidualExceeded
        }
        for row in 0..<3 {
            let reconstructed =
                linear[row * 3] * inverseTranslation[0]
                + linear[row * 3 + 1] * inverseTranslation[1]
                + linear[row * 3 + 2] * inverseTranslation[2]
                + translation[row]
            let denominator = max(1, abs(translation[row]))
            guard reconstructed.isFinite, abs(reconstructed) / denominator <= tolerance else {
                throw SpatialContractError.inverseResidualExceeded
            }
        }
        return [
            inverseLinear[0], inverseLinear[1], inverseLinear[2], inverseTranslation[0],
            inverseLinear[3], inverseLinear[4], inverseLinear[5], inverseTranslation[1],
            inverseLinear[6], inverseLinear[7], inverseLinear[8], inverseTranslation[2],
            0, 0, 0, 1,
        ].map { $0 == 0 ? 0 : $0 }
    }

    private static func determinant3x3(_ matrix: [Double]) -> Double {
        matrix[0] * (matrix[4] * matrix[8] - matrix[5] * matrix[7])
            - matrix[1] * (matrix[3] * matrix[8] - matrix[5] * matrix[6])
            + matrix[2] * (matrix[3] * matrix[7] - matrix[4] * matrix[6])
    }

    private static func inverse3x3(_ matrix: [Double], determinant: Double) -> [Double] {
        [
            (matrix[4] * matrix[8] - matrix[5] * matrix[7]) / determinant,
            (matrix[2] * matrix[7] - matrix[1] * matrix[8]) / determinant,
            (matrix[1] * matrix[5] - matrix[2] * matrix[4]) / determinant,
            (matrix[5] * matrix[6] - matrix[3] * matrix[8]) / determinant,
            (matrix[0] * matrix[8] - matrix[2] * matrix[6]) / determinant,
            (matrix[2] * matrix[3] - matrix[0] * matrix[5]) / determinant,
            (matrix[3] * matrix[7] - matrix[4] * matrix[6]) / determinant,
            (matrix[1] * matrix[6] - matrix[0] * matrix[7]) / determinant,
            (matrix[0] * matrix[4] - matrix[1] * matrix[3]) / determinant,
        ]
    }

    private static func infinityNorm3x3(_ matrix: [Double]) -> Double {
        var result = 0.0
        for row in 0..<3 {
            let offset = row * 3
            result = max(
                result,
                abs(matrix[offset]) + abs(matrix[offset + 1]) + abs(matrix[offset + 2])
            )
        }
        return result
    }

    private static func inverseResidual(_ left: [Double], _ right: [Double]) -> Double {
        var result = 0.0
        for row in 0..<3 {
            var rowResidual = 0.0
            for column in 0..<3 {
                var product = 0.0
                for inner in 0..<3 {
                    product += left[row * 3 + inner] * right[inner * 3 + column]
                }
                rowResidual += abs(product - (row == column ? 1 : 0))
            }
            result = max(result, rowResidual)
        }
        return result
    }
}
