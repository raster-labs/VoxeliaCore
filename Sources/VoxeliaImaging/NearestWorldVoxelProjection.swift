// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif

#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaSpatial

/// Shared world-space nearest selection. Continuous coordinates provide only a
/// search hint; certified boundary order determines support, cells and ties.
struct NearestWorldVoxelProjection: Sendable {
    private let geometry: VoxelCenterGeometry
    private let order: CartesianFrameCoordinateOrder

    init(geometry: VoxelCenterGeometry) {
        self.geometry = geometry
        order = CartesianFrameCoordinateOrder(frame: geometry.frame)
    }

    func indices(at point: FinitePoint3D, hint: FinitePoint3D?) -> ScalarNearestVoxelIndices {
        ScalarNearestVoxelIndices(
            x: nearest(point, axis: .x, count: geometry.dimensions.x, spacing: geometry.spacing.x, hint: hint?.x),
            y: nearest(point, axis: .y, count: geometry.dimensions.y, spacing: geometry.spacing.y, hint: hint?.y),
            z: nearest(point, axis: .z, count: geometry.dimensions.z, spacing: geometry.spacing.z, hint: hint?.z))
    }

    private func nearest(_ point: FinitePoint3D, axis: FrameCoordinateAxis,
        count: Int, spacing: Double, hint: Double?) -> Int? {
        var coordinate = order.coordinate(of: point, axis: axis)
        guard coordinate.compareToHalfInteger(after: -1, scale: spacing) >= 0,
            coordinate.compareToHalfInteger(after: count - 1, scale: spacing) <= 0 else { return nil }
        if count == 1 { return 0 }
        if let hint, hint.isFinite,
            let candidate = Int(exactly: min(Double(count - 1), max(0, hint)).rounded(.toNearestOrAwayFromZero)),
            (0..<count).contains(candidate),
            (candidate == 0 || coordinate.compareToHalfInteger(after: candidate - 1, scale: spacing) >= 0),
            (candidate == count - 1 || coordinate.compareToHalfInteger(after: candidate, scale: spacing) < 0) {
            return candidate
        }
        // A failed or rounded hint cannot change the answer. Search is bounded
        // by the dimension bit width; exact ties select the increasing index.
        var lower = 0
        var upper = count - 1
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if coordinate.compareToHalfInteger(after: middle, scale: spacing) >= 0 {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }
}
