// SPDX-License-Identifier: MIT

import Testing
@testable import VoxeliaCPU
@testable import VoxeliaCompression
@testable import VoxeliaCore
@testable import VoxeliaExecution
@testable import VoxeliaGeometry
@testable import VoxeliaImaging
@testable import VoxeliaInteraction
@testable import VoxeliaMetal
@testable import VoxeliaPhotorealistic
@testable import VoxeliaRendering
@testable import VoxeliaSpatial
@testable import VoxeliaStorage

@Test("Every production target remains a PH-00 compile skeleton")
func productionTargetsRemainCompileSkeletons() {
    #expect(VoxeliaSpatialPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaCorePH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaStoragePH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaExecutionPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaImagingPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaGeometryPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaRenderingPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaInteractionPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaCPUPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaMetalPH00CompileMarker.phase == "PH-00")
}

@Test("Compression remains boundary-only")
func compressionRemainsBoundaryOnly() {
    #expect(VoxeliaCompressionPH00CompileMarker.disposition == "boundary-only")
}

@Test("Photorealistic remains deferred")
func photorealisticRemainsDeferred() {
    #expect(VoxeliaPhotorealisticPH00CompileMarker.disposition == "deferred")
}
