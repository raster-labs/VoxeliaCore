// SPDX-License-Identifier: MIT
import Foundation
import Testing

@Suite("Native bounded actual-positive presentation", .serialized)
struct RenderPresentationPipelineNativeTests {
    #if os(macOS)
    @Test("one packaged native viewport proves default-one, bounded-two and default-one with complete actual receipts")
    func physicalPipeline() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for phase in 0...4 {
        let output = root.appendingPathComponent(".build/post-ph12-direct-presentation/pipeline-native-\(phase).json")
        let log = output.deletingPathExtension().appendingPathExtension("runner.log")
        _ = FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", root.appendingPathComponent("Tools/plane_presentation_probe.py").path,
            "--configuration", "release", "--scenario", "pipeline", "--output", output.path]
        if phase < 4 { process.arguments?.append(contentsOf: ["--pipeline-phase", String(phase)]) }
        else { process.arguments?.append("--pipeline-idle-bursts") }
        process.standardOutput = handle; process.standardError = handle
        try process.run(); process.waitUntilExit()
        let diagnostic = try String(contentsOf: log, encoding: .utf8)
        try #require(process.terminationReason == .exit && process.terminationStatus == 0,
            "Native pipeline witness failed: \(diagnostic)")
        }
    }
    #endif
}
