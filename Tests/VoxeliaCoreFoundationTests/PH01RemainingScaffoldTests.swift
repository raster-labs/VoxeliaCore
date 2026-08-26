// SPDX-License-Identifier: MIT

import Testing
@testable import VoxeliaCPU
@testable import VoxeliaCompression
@testable import VoxeliaExecution
@testable import VoxeliaGeometry
@testable import VoxeliaImaging
@testable import VoxeliaInteraction
@testable import VoxeliaMetal
@testable import VoxeliaPhotorealistic
@testable import VoxeliaRendering
@testable import VoxeliaStorage

@Test("Targets outside PH01 remain their prior bounded scaffolds")
func targetsOutsidePH01RemainBoundedScaffolds() {
    #expect(VoxeliaStoragePH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaExecutionPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaImagingPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaGeometryPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaRenderingPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaInteractionPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaCPUPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaMetalPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaCompressionPH00CompileMarker.disposition == "boundary-only")
    #expect(VoxeliaPhotorealisticPH00CompileMarker.disposition == "deferred")
}
