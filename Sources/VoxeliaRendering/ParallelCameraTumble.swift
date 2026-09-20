// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaRendering supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaRendering requires Apple Silicon ARM64.")
#endif

import Foundation
import VoxeliaSpatial

extension ParallelRenderCamera {
    /// One simultaneous rotation about the central finite ray's midpoint.
    /// The rotation vector is elevation along columns minus azimuth along rows;
    /// its length is the angle. Unlike `orbited`, this is not ordered yaw/pitch.
    /// Recognition, input signs, bounds and event batching remain caller policy.
    public func tumbled(
        azimuthRadians: Double, elevationRadians: Double, in viewport: RenderViewport
    ) throws -> Self {
        let angle = hypot(azimuthRadians, elevationRadians)
        guard azimuthRadians.isFinite, elevationRadians.isFinite, angle.isFinite else {
            throw RenderingContractError.cameraArithmeticOverflow
        }
        if angle == 0 { return self }
        do {
            // Divide before combining basis vectors: finite angles must not
            // overflow merely while constructing the direction of their axis.
            let horizontal = azimuthRadians / angle
            let vertical = elevationRadians / angle
            let axis = try FiniteVector3D(
                x: vertical * columnDirection.x - horizontal * rowDirection.x,
                y: vertical * columnDirection.y - horizontal * rowDirection.y,
                z: vertical * columnDirection.z - horizontal * rowDirection.z).normalized()
            let forward = try viewDirection.vector.rotated(around: axis, angleRadians: angle).normalized()
            let across = try columnDirection.vector.rotated(around: axis, angleRadians: angle)
            let down = try forward.vector.cross(across).normalized()
            let right = try down.vector.cross(forward.vector).normalized()
            let midpoint = try nearPlaneCenter(in: viewport)
                .adding(viewDirection.vector.scaled(by: depth / 2))
            let origin = try midpoint
                .adding(forward.vector.scaled(by: -depth / 2))
                .adding(right.vector.scaled(by: -columnSpacing * (Double(viewport.columns - 1) / 2)))
                .adding(down.vector.scaled(by: -rowSpacing * (Double(viewport.rows - 1) / 2)))
            return try Self(nearPlaneOrigin: origin, columnDirection: right, rowDirection: down,
                viewDirection: forward, columnSpacing: columnSpacing, rowSpacing: rowSpacing, depth: depth)
        } catch let error as RenderingContractError {
            throw error
        } catch {
            throw RenderingContractError.cameraArithmeticOverflow
        }
    }
}
