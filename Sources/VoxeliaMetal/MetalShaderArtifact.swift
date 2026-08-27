// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import VoxeliaCore

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
  #error("VoxeliaMetal supports Apple operating systems only.")
#endif

#if !arch(arm64)
  #error("VoxeliaMetal requires Apple Silicon ARM64.")
#endif

public struct MetalShaderArtifactManifest: Codable, Equatable, Sendable {
  public let schemaVersion: String
  public let sourceSha256: String
  public let metallibSha256: String
  public let compiler: String
  public let target: String
  public let entryPoints: [String]
}

public enum MetalShaderAuthority {
  public static let sourceSha256 =
    "8c1fca0742aa6b233c2e2f81ae78839f8476121ba30ebf0b9d6d8922d94ea7b4"
  public static let requiredEntryPoint = "voxeliaVolumeRaycast"

  public static func stagedArtifact() throws -> (
    manifest: MetalShaderArtifactManifest,
    bytes: [UInt8]
  ) {
    let platform = artifactPlatformName
    guard
      let manifestURL = Bundle.module.url(
        forResource: "VoxeliaVolume-\(platform).manifest",
        withExtension: "json",
        subdirectory: "Metal"
      ),
      let libraryURL = Bundle.module.url(
        forResource: "VoxeliaVolume-\(platform)",
        withExtension: "metallib",
        subdirectory: "Metal"
      ),
      let manifestData = try? Data(contentsOf: manifestURL),
      let libraryData = try? Data(contentsOf: libraryURL)
    else {
      throw MetalContractError.shaderArtifactMissing
    }
    guard
      let manifest = try? JSONDecoder().decode(
        MetalShaderArtifactManifest.self,
        from: manifestData
      ),
      manifest.schemaVersion == "1.0.0",
      manifest.sourceSha256 == sourceSha256,
      manifest.entryPoints == [requiredEntryPoint]
    else {
      throw MetalContractError.shaderManifestInvalid
    }
    let alphabet = Array("0123456789abcdef".utf8)
    let observedBytes = SHA256.hash(data: libraryData).reduce(into: [UInt8]()) { result, byte in
      result.append(alphabet[Int(byte >> 4)])
      result.append(alphabet[Int(byte & 0x0F)])
    }
    let observed = String(decoding: observedBytes, as: UTF8.self)
    guard observed == manifest.metallibSha256 else {
      throw MetalContractError.shaderArtifactDigestMismatch
    }
    return (manifest, Array(libraryData))
  }

  private static var artifactPlatformName: String {
    #if os(macOS)
      "macos"
    #elseif os(iOS)
      "ios"
    #elseif os(tvOS)
      "tvos"
    #elseif os(visionOS)
      "visionos"
    #else
      "unsupported"
    #endif
  }
}
