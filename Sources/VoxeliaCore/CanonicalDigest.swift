// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaCore requires Apple Silicon ARM64.")
#endif

import CryptoKit
import Foundation

public struct VoxeliaDigest: Hashable, Sendable, CustomStringConvertible {
    public static let byteCount = 32

    public let bytes: [UInt8]

    public init(bytes: [UInt8]) throws {
        guard bytes.count == Self.byteCount else {
            throw CoreContractError.invalidDigestByteCount(actual: bytes.count)
        }
        self.bytes = bytes
    }

    public init(hex: String) throws {
        guard hex.utf8.count == Self.byteCount * 2 else {
            throw CoreContractError.invalidDigestHex
        }
        var decoded = [UInt8]()
        decoded.reserveCapacity(Self.byteCount)
        var iterator = hex.utf8.makeIterator()
        while let highCharacter = iterator.next(), let lowCharacter = iterator.next() {
            guard let high = Self.nibble(highCharacter),
                  let low = Self.nibble(lowCharacter) else {
                throw CoreContractError.invalidDigestHex
            }
            decoded.append((high << 4) | low)
        }
        try self.init(bytes: decoded)
    }

    init(uncheckedBytes: [UInt8]) {
        self.bytes = uncheckedBytes
    }

    public var hex: String {
        let alphabet = Array("0123456789abcdef".utf8)
        var result = [UInt8]()
        result.reserveCapacity(Self.byteCount * 2)
        for byte in bytes {
            result.append(alphabet[Int(byte >> 4)])
            result.append(alphabet[Int(byte & 0x0F)])
        }
        return String(decoding: result, as: UTF8.self)
    }

    public var description: String { hex }

    private static func nibble(_ character: UInt8) -> UInt8? {
        switch character {
        case 48...57: character - 48
        case 97...102: character - 97 + 10
        default: nil
        }
    }
}

public struct VoxeliaDigestDomain: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) throws {
        let bytes = Array(rawValue.utf8)
        let allowed = bytes.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
        }
        guard (1...96).contains(bytes.count),
              rawValue.hasPrefix("voxelia."),
              !rawValue.hasSuffix("."),
              !rawValue.contains(".."),
              allowed else {
            throw CoreContractError.invalidDigestDomain
        }
        self.rawValue = rawValue
    }

    public var description: String { rawValue }
}

public struct CanonicalDigestEncoder {
    private static let protocolPrefix = Array("VoxeliaCanonicalDigest.v1\0".utf8)

    private var hasher: CryptoKit.SHA256

    public init(domain: VoxeliaDigestDomain) {
        var hasher = CryptoKit.SHA256()
        Self.update(&hasher, bytes: Self.protocolPrefix)
        self.hasher = hasher
        appendRecord(tag: 0x01, payload: Array(domain.rawValue.utf8))
    }

    public mutating func append(_ value: Bool) {
        appendRecord(tag: 0x10, payload: [value ? 1 : 0])
    }

    public mutating func append(_ value: UInt8) {
        appendRecord(tag: 0x11, payload: [value])
    }

    public mutating func append(_ value: UInt32) {
        appendRecord(tag: 0x12, payload: Self.littleEndianBytes(UInt64(value), count: 4))
    }

    public mutating func append(_ value: UInt64) {
        appendRecord(tag: 0x13, payload: Self.littleEndianBytes(value, count: 8))
    }

    public mutating func append(_ value: Int64) {
        appendRecord(
            tag: 0x14,
            payload: Self.littleEndianBytes(UInt64(bitPattern: value), count: 8)
        )
    }

    public mutating func append(_ value: Double) throws {
        guard value.isFinite else {
            throw CoreContractError.nonFiniteCanonicalScalar
        }
        appendRecord(
            tag: 0x15,
            payload: Self.littleEndianBytes(value == 0 ? 0 : value.bitPattern, count: 8)
        )
    }

    public mutating func append(_ value: String) {
        appendRecord(tag: 0x20, payload: Array(value.utf8))
    }

    public mutating func append(bytes: [UInt8]) {
        appendRecord(tag: 0x21, payload: bytes)
    }

    public mutating func append(_ value: VoxeliaDigest) {
        appendRecord(tag: 0x22, payload: value.bytes)
    }

    public func finalize() -> VoxeliaDigest {
        let copy = hasher
        return VoxeliaDigest(uncheckedBytes: Array(copy.finalize()))
    }

    private mutating func appendRecord(tag: UInt8, payload: [UInt8]) {
        Self.update(&hasher, bytes: [tag])
        Self.update(
            &hasher,
            bytes: Self.littleEndianBytes(UInt64(payload.count), count: 8)
        )
        Self.update(&hasher, bytes: payload)
    }

    private static func littleEndianBytes(_ value: UInt64, count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64($0 * 8)) }
    }

    private static func update(_ hasher: inout CryptoKit.SHA256, bytes: [UInt8]) {
        bytes.withUnsafeBytes { buffer in
            unsafe hasher.update(bufferPointer: buffer)
        }
    }
}

public struct VoxeliaOpaqueIdentity: Hashable, Sendable, CustomStringConvertible {
    public let domain: VoxeliaDigestDomain
    public let digest: VoxeliaDigest

    public init(domain: VoxeliaDigestDomain, canonicalPayload: [UInt8]) {
        var encoder = CanonicalDigestEncoder(domain: domain)
        encoder.append(bytes: canonicalPayload)
        self.domain = domain
        self.digest = encoder.finalize()
    }

    public var description: String { "\(domain.rawValue):\(digest.hex)" }
}
