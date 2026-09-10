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
  static let swiftPMResourceBundleName = "VoxeliaCore_VoxeliaMetal.bundle"
  public static let sourceSha256 =
    "ca72a1f00539d2980d916c8a73c0b01913f7418a003288b627e5fd2ce21f3b1a"
  public static let requiredEntryPoint = "voxeliaVolumeRaycast"
  public static let presentationVertexEntryPoint = "voxeliaPresentationVertex"
  public static let presentationFragmentEntryPoint = "voxeliaPresentationFragment"
  static let displayFragmentEntryPoint = "voxeliaDisplayFragment"
  public static let scalarPlaneEntryPoint = "voxeliaScalarPlane"
  static let encodedSRGB8FragmentEntryPoint = "voxeliaEncodedSRGB8Fragment"
  public static let requiredEntryPoints = [
    requiredEntryPoint,
    presentationVertexEntryPoint,
    presentationFragmentEntryPoint,
    displayFragmentEntryPoint,
    scalarPlaneEntryPoint,
    encodedSRGB8FragmentEntryPoint,
  ]

  public static func stagedArtifact() throws -> (
    manifest: MetalShaderArtifactManifest,
    bytes: [UInt8]
  ) {
    let platform = artifactPlatformName
    guard
      let resourceDirectory = artifactResourceDirectoryURL(
        applicationResourceURL: Bundle.main.resourceURL,
        isPackagedApplication: Bundle.main.bundleURL.pathExtension == "app",
        developerResourceDirectory: {
          Bundle.module.resourceURL?.appendingPathComponent("Metal", isDirectory: true)
        }
      )
    else {
      throw MetalContractError.shaderArtifactMissing
    }
    guard
      let manifestURL = URL(
        string: "VoxeliaVolume-\(platform).manifest.json",
        relativeTo: resourceDirectory
      ),
      let libraryURL = URL(
        string: "VoxeliaVolume-\(platform).metallib",
        relativeTo: resourceDirectory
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
      manifest.entryPoints == requiredEntryPoints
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

  static func artifactResourceDirectoryURL(
    applicationResourceURL: URL?,
    isPackagedApplication: Bool,
    developerResourceDirectory: () -> URL?
  ) -> URL? {
    if isPackagedApplication {
      guard let applicationResourceURL else { return nil }
      let packagedDirectory = applicationResourceURL
        .appendingPathComponent(swiftPMResourceBundleName, isDirectory: true)
        .appendingPathComponent("Metal", isDirectory: true)
      guard FileManager.default.fileExists(atPath: packagedDirectory.path) else {
        return nil
      }
      return packagedDirectory
    }
    return developerResourceDirectory()
  }

  private static var artifactPlatformName: String {
    #if os(macOS)
      "macos"
    #elseif os(iOS) && targetEnvironment(simulator)
      // The iOS Simulator executes device-independent AIR compiled for the
      // iphonesimulator SDK; the device slice is not loadable there.
      "ios-simulator"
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
