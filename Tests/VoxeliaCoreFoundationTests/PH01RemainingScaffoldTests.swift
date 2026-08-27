// SPDX-License-Identifier: MIT

import Testing
@testable import VoxeliaCompression
@testable import VoxeliaExecution
@testable import VoxeliaImaging
@testable import VoxeliaInteraction
@testable import VoxeliaMetal
@testable import VoxeliaPhotorealistic
@testable import VoxeliaRendering
@testable import VoxeliaStorage

@Test("Deferred targets remain their prior bounded scaffolds")
func deferredTargetsRemainBoundedScaffolds() {
    #expect(VoxeliaInteractionPH00CompileMarker.phase == "PH-00")
    #expect(VoxeliaCompressionPH00CompileMarker.disposition == "boundary-only")
    #expect(VoxeliaPhotorealisticPH00CompileMarker.disposition == "deferred")
}
