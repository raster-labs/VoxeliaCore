// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCPU supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCPU requires Apple Silicon ARM64.")
#endif

import VoxeliaCore

public struct ReferenceImage: Hashable, Sendable {
    public let columns: Int
    public let rows: Int
    public let pixels: [ReferencePremultipliedRGBA]
    public let contentIdentity: VoxeliaDigest

    public init(
        columns: Int,
        rows: Int,
        pixels: [ReferencePremultipliedRGBA]
    ) throws {
        guard columns > 0, rows > 0 else {
            throw CPUContractError.invalidImageDimensions(columns: columns, rows: rows)
        }
        let expected: Int
        do {
            expected = try VoxeliaCheckedArithmetic.product(
                [columns, rows], field: "referenceImagePixelCount"
            )
        } catch {
            throw CPUContractError.invalidImageDimensions(columns: columns, rows: rows)
        }
        guard pixels.count == expected else {
            throw CPUContractError.pixelCountMismatch(expected: expected, actual: pixels.count)
        }
        self.columns = columns
        self.rows = rows
        self.pixels = pixels
        contentIdentity = try Self.makeContentIdentity(
            columns: columns,
            rows: rows,
            pixels: pixels
        )
    }

    public func pixel(column: Int, row: Int) -> ReferencePremultipliedRGBA? {
        guard (0..<columns).contains(column), (0..<rows).contains(row) else { return nil }
        return pixels[column + row * columns]
    }

    public var rgba8: [UInt8] {
        pixels.flatMap(ReferenceDisplayEncoding.rgba8)
    }

    private static func makeContentIdentity(
        columns: Int,
        rows: Int,
        pixels: [ReferencePremultipliedRGBA]
    ) throws -> VoxeliaDigest {
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.cpu.reference-image.v1")
        )
        encoder.append(UInt64(columns))
        encoder.append(UInt64(rows))
        for pixel in pixels {
            try encoder.append(pixel.red)
            try encoder.append(pixel.green)
            try encoder.append(pixel.blue)
            try encoder.append(pixel.opacity)
        }
        return encoder.finalize()
    }
}
