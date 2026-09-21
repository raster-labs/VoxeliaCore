// SPDX-License-Identifier: MIT
#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaCore tests support Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaCore tests require Apple Silicon ARM64.")
#endif
import Testing
import VoxeliaRendering

struct PlaneOverlayOrderTests {
    @Test("mixed order is explicit and its identity is independent of admission ceiling")
    func order() throws {
        let entries: [RenderPlaneOverlayOrder.Entry] = [.scalarLayer(1), .maskAppearance(0), .scalarLayer(0)]
        let order = try RenderPlaneOverlayOrder(entries: entries, maskAppearanceCount: 1,
            scalarLayerCount: 2, maximumLayers: 3)
        #expect(order.entries == entries)
        #expect(order.contentIdentity == (try RenderPlaneOverlayOrder(entries: entries,
            maskAppearanceCount: 1, scalarLayerCount: 2, maximumLayers: 20)).contentIdentity)
        #expect(order.contentIdentity != (try RenderPlaneOverlayOrder(entries: entries.reversed(),
            maskAppearanceCount: 1, scalarLayerCount: 2, maximumLayers: 3)).contentIdentity)
    }

    @Test("missing, duplicate and out-of-domain entries cannot silently change composition")
    func invalidEntries() {
        let cases: [[RenderPlaneOverlayOrder.Entry]] = [[], [.maskAppearance(0)],
            [.maskAppearance(0), .maskAppearance(0)], [.maskAppearance(0), .scalarLayer(1)],
            [.maskAppearance(-1), .scalarLayer(0)], [.scalarLayer(0), .scalarLayer(0)]]
        for entries in cases {
            #expect(throws: RenderingContractError.invalidVolumeMasking) {
                try RenderPlaneOverlayOrder(entries: entries, maskAppearanceCount: 1,
                    scalarLayerCount: 1, maximumLayers: 2)
            }
        }
    }

    @Test("capacity and count overflow refuse before permutation scratch")
    func limits() {
        #expect(throws: ScalarPlaneContractError.workOverflow) {
            try RenderPlaneOverlayOrder(entries: [], maskAppearanceCount: Int.max,
                scalarLayerCount: 1, maximumLayers: Int.max)
        }
        #expect(throws: ScalarPlaneContractError.sampleBudgetExceeded) {
            try RenderPlaneOverlayOrder(entries: [], maskAppearanceCount: 2,
                scalarLayerCount: 1, maximumLayers: 2)
        }
        #expect(throws: ScalarPlaneContractError.invalidBudget) {
            try RenderPlaneOverlayOrder(entries: [], maskAppearanceCount: -1,
                scalarLayerCount: 1, maximumLayers: 2)
        }
    }
}
