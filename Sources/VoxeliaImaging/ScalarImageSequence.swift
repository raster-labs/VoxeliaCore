// SPDX-License-Identifier: MIT

#if !(os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
    #error("VoxeliaImaging supports Apple operating systems only.")
#endif
#if !arch(arm64)
    #error("VoxeliaImaging requires Apple Silicon ARM64.")
#endif

import VoxeliaCore
import VoxeliaSpatial

/// An exact plane view of existing immutable storage. It retains the backing
/// field, including its full resident allocation; constructing a view neither
/// copies pixels nor creates an independently budgeted resident resource.
public struct NativeScalarPlane: Hashable, Sendable {
    public let field: ScalarImageField
    public let zIndex: Int
    public let planeIdentity: VoxeliaDigest
    public var width: Int { field.volume.layout.dimensions.x }
    public var height: Int { field.volume.layout.dimensions.y }

    public init(field: ScalarImageField, zIndex: Int) throws {
        let depth = field.volume.layout.dimensions.z
        guard (0..<depth).contains(zIndex) else {
            throw ImagingContractError.indexOutOfBounds(axis: .z, index: zIndex, upperBound: depth)
        }
        self.field = field
        self.zIndex = zIndex
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.imaging.scalar-plane.v1"))
        encoder.append(field.fieldIdentity)
        encoder.append(UInt64(zIndex))
        planeIdentity = encoder.finalize()
    }

    public func worldCenter(x: Int, y: Int) throws -> FinitePoint3D {
        try field.volume.geometry.worldCenter(x: x, y: y, z: zIndex)
    }

    public func storedInteger(x: Int, y: Int, component: Int = 0) throws -> Int64 {
        try field.volume.storedInteger(x: x, y: y, z: zIndex, component: component)
    }

    /// Native sample centres of this plane, retaining the source coordinate units.
    /// This describes the existing view; it allocates no pixels or new resource.
    public func samplingGrid() throws -> ScalarSamplingGrid {
        let geometry = field.volume.geometry
        return try ScalarSamplingGrid(frame: CartesianFrame3D(
            origin: worldCenter(x: 0, y: 0),
            xAxis: geometry.frame.xAxis, yAxis: geometry.frame.yAxis, zAxis: geometry.frame.zAxis),
            columns: width, rows: height,
            columnSpacing: geometry.spacing.x, rowSpacing: geometry.spacing.y)
    }
}

/// A frame keeps its own geometry and calibration through its plane. Coordinate
/// space and time are optional evidence, never inferred from array order. An
/// absent space identity does not establish registration with another frame.
public struct ScalarImageFrame: Hashable, Sendable {
    public let identity: VoxeliaOpaqueIdentity
    public let plane: NativeScalarPlane
    public let coordinateSpaceIdentity: VoxeliaOpaqueIdentity?
    public let timeOffsetSeconds: Double?
    public let contentIdentity: VoxeliaDigest

    public init(
        identity: VoxeliaOpaqueIdentity, plane: NativeScalarPlane,
        coordinateSpaceIdentity: VoxeliaOpaqueIdentity? = nil,
        timeOffsetSeconds: Double? = nil
    ) throws {
        if let timeOffsetSeconds, !timeOffsetSeconds.isFinite || timeOffsetSeconds < 0 {
            throw ImagingContractError.invalidImageFrameTime
        }
        self.identity = identity
        self.plane = plane
        self.coordinateSpaceIdentity = coordinateSpaceIdentity
        self.timeOffsetSeconds = timeOffsetSeconds.map { $0 == 0 ? 0 : $0 }
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.imaging.scalar-image-frame.v1"))
        encoder.append(identity.digest)
        encoder.append(plane.planeIdentity)
        if let coordinateSpaceIdentity {
            encoder.append("space")
            encoder.append(coordinateSpaceIdentity.digest)
        } else {
            encoder.append("no-space")
        }
        if let timeOffsetSeconds {
            encoder.append("time")
            try encoder.append(timeOffsetSeconds)
        } else {
            encoder.append("no-time")
        }
        contentIdentity = encoder.finalize()
    }
}

/// Ordered frame access without flattening frame-specific values or geometry.
/// Order is supplied by the ingress owner. A sequence is not proof that its
/// frames form a regular spatial volume or a uniformly timed playback stream.
/// Storage/execution owners remain responsible for aggregate resident budgets.
public struct ScalarImageSequence: Hashable, Sendable {
    public let frames: [ScalarImageFrame]
    public let contentIdentity: VoxeliaDigest

    public init(frames: [ScalarImageFrame], maximumFrameCount: Int) throws {
        guard maximumFrameCount > 0 else { throw ImagingContractError.invalidImageSequenceLimit }
        guard !frames.isEmpty else { throw ImagingContractError.emptyImageSequence }
        guard frames.count <= maximumFrameCount else {
            throw ImagingContractError.imageSequenceFrameLimitExceeded(
                requested: frames.count, maximum: maximumFrameCount)
        }
        var identities = Set<VoxeliaOpaqueIdentity>()
        var encoder = CanonicalDigestEncoder(
            domain: try VoxeliaDigestDomain("voxelia.imaging.scalar-image-sequence.v1"))
        encoder.append(UInt64(frames.count))
        for frame in frames {
            guard identities.insert(frame.identity).inserted else {
                throw ImagingContractError.duplicateImageFrameIdentity
            }
            encoder.append(frame.contentIdentity)
        }
        self.frames = frames
        contentIdentity = encoder.finalize()
    }
}
