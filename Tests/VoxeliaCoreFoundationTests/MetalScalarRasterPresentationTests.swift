// SPDX-License-Identifier: MIT

import Foundation
import Testing

@Suite("Scalar raster native presentation", .serialized)
struct MetalScalarRasterPresentationTests {
  #if os(macOS)
    @Test("a retained curved raster completes on glass in an isolated AppKit application")
    func physicalRasterPresentation() throws {
      let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      #if DEBUG
        let configuration = "debug"
      #else
        let configuration = "release"
      #endif
      let directory = root.appendingPathComponent(".build/post-ph12-direct-presentation")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let output = directory.appendingPathComponent("raster-app-probe-\(configuration).json")
      let log = directory.appendingPathComponent("raster-app-probe-\(configuration).runner.log")
      FileManager.default.createFile(atPath: log.path, contents: nil)
      let handle = try FileHandle(forWritingTo: log)
      defer { try? handle.close() }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = ["python3", root.appendingPathComponent("Tools/plane_presentation_probe.py").path,
        "--configuration", configuration, "--scenario", "raster", "--output", output.path]
      process.standardOutput = handle
      process.standardError = handle
      try process.run()
      process.waitUntilExit()
      let diagnostic = try String(contentsOf: log, encoding: .utf8)
      try #require(process.terminationReason == .exit && process.terminationStatus == 0,
        "Isolated plane application failed: \(diagnostic)")
      let record = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any])
      #expect(record["onGlass"] as? Bool == true)
      #expect(record["warmupEvidence"] as? String == "scheduled")
      let raster = try #require(record["raster"] as? [String: Any])
      #expect(raster["rowCount"] as? Int == 128)
      #expect(raster["distinctRowOrigins"] as? Bool == true)
      #expect(raster["actualGeometryIdentityRetained"] as? Bool == true)
      #expect(raster["sourceBindingsMatched"] as? Bool == true)
    }
  #endif
}
