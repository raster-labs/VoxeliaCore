// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Canonical scalar image fields and sequences")
struct ScalarImageContractTests {
    @Test("reduction preserves source authority and cannot satisfy a source-only request")
    func sourceAndDerivedStayDistinct() throws {
        let original = try PH03Fixture.volume(dimensions: (1, 1, 5), values: [0, 10, 20, 30, 40])
        let source = try ScalarImageField(sourceVolume: original)
        let reduced = try ScalarVolumeAreaReduction.reduce(
            original, along: .z, to: 3, maximumByteCount: 3)
        let derived = try source.deriving(reduced, operation: identity(1))
        let twiceDerived = try derived.deriving(reduced, operation: identity(2))
        #expect(try source.requireSourceVolume() == original)
        #expect(throws: ImagingContractError.sourceFieldRequired) { try derived.requireSourceVolume() }
        #expect(throws: ImagingContractError.sourceFieldRequired) { try twiceDerived.requireSourceVolume() }
        #expect(twiceDerived.sourceIdentity == original.sourceIdentity)
        #expect(twiceDerived.sourceContentIdentity == original.contentIdentity)
        #expect(derived.provenance == .derived(parentField: source.fieldIdentity, operation: try identity(1)))
        #expect(twiceDerived.provenance == .derived(parentField: derived.fieldIdentity, operation: try identity(2)))
        #expect(derived.fieldIdentity != twiceDerived.fieldIdentity)
        #expect(try original.storedInteger(x: 0, y: 0, z: 4) == 40)
        #expect(try derived.volume.storedInteger(x: 0, y: 0, z: 0) == 4)
    }

    @Test("identical voxels do not erase source or operation identity")
    func provenanceIsIdentityBearing() throws {
        let volume = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [9])
        let other = try replacing(volume, calibration: .identity, sourceIdentity: identity(99))
        #expect(volume.contentIdentity == other.contentIdentity)
        let first = try ScalarImageField(sourceVolume: volume)
        let second = try ScalarImageField(sourceVolume: other)
        #expect(first.fieldIdentity != second.fieldIdentity)
        let derived = try first.deriving(volume, operation: identity(1))
        #expect(derived.fieldIdentity != first.fieldIdentity)
        #expect(try derived != first.deriving(volume, operation: identity(2)))
        #expect(try derived == first.deriving(volume, operation: identity(1)))
    }

    @Test("plane indexing retains exact source samples and world centers")
    func planeView() throws {
        let volume = try PH03Fixture.volume(
            dimensions: VolumeDimensions(x: 2, y: 3, z: 2),
            values: Array(0..<12), origin: FinitePoint3D(x: 10, y: 20, z: 30),
            spacing: VoxelSpacing3D(x: 0.5, y: 1.5, z: 2.5))
        let field = try ScalarImageField(sourceVolume: volume)
        let plane = try NativeScalarPlane(field: field, zIndex: 1)
        #expect(plane.width == 2 && plane.height == 3)
        #expect(try plane.storedInteger(x: 1, y: 2) == 11)
        #expect(try plane.worldCenter(x: 1, y: 2) == FinitePoint3D(x: 10.5, y: 23, z: 32.5))
        #expect(plane.field.volume.storage == volume.storage)
        #expect(throws: ImagingContractError.indexOutOfBounds(axis: .z, index: 2, upperBound: 2)) {
            try NativeScalarPlane(field: field, zIndex: 2)
        }
        #expect(throws: ImagingContractError.indexOutOfBounds(axis: .x, index: 2, upperBound: 2)) {
            try plane.storedInteger(x: 2, y: 0)
        }
    }

    @Test("sequence preserves frame-specific calibration, space, timing and explicit order")
    func framesAreNotFlattened() throws {
        let volume = try PH03Fixture.volume(dimensions: (1, 1, 2), values: [10, 20])
        let transformed = try replacing(volume, calibration: LinearCalibration(slope: -2, intercept: 7),
                                        sourceIdentity: identity(90))
        let first = try ScalarImageFrame(identity: identity(1),
            plane: NativeScalarPlane(field: ScalarImageField(sourceVolume: volume), zIndex: 0),
            coordinateSpaceIdentity: identity(20), timeOffsetSeconds: 0.25)
        let second = try ScalarImageFrame(identity: identity(2),
            plane: NativeScalarPlane(field: ScalarImageField(sourceVolume: transformed), zIndex: 1))
        var frames = [first, second]
        let sequence = try ScalarImageSequence(frames: frames, maximumFrameCount: 2)
        frames.removeAll()
        #expect(sequence.frames.count == 2)
        #expect(sequence.frames[1].coordinateSpaceIdentity == nil)
        #expect(sequence.frames[1].timeOffsetSeconds == nil)
        #expect(try sequence.frames[1].plane.field.volume.calibratedValue(x: 0, y: 0, z: 1) == -33)
        #expect(sequence.contentIdentity != (try ScalarImageSequence(
            frames: [second, first], maximumFrameCount: 2)).contentIdentity)
        let changedTime = try ScalarImageFrame(identity: first.identity, plane: first.plane,
            coordinateSpaceIdentity: first.coordinateSpaceIdentity, timeOffsetSeconds: 0.5)
        #expect(first.contentIdentity != changedTime.contentIdentity)
    }

    @Test("frame and sequence admission refuse ambiguity and invalid timing")
    func sequenceRefusals() throws {
        let field = try ScalarImageField(sourceVolume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [9]))
        let plane = try NativeScalarPlane(field: field, zIndex: 0)
        let frame = try ScalarImageFrame(identity: identity(1), plane: plane)
        #expect(throws: ImagingContractError.invalidImageSequenceLimit) {
            try ScalarImageSequence(frames: [frame], maximumFrameCount: 0)
        }
        #expect(throws: ImagingContractError.emptyImageSequence) {
            try ScalarImageSequence(frames: [], maximumFrameCount: 1)
        }
        #expect(throws: ImagingContractError.imageSequenceFrameLimitExceeded(requested: 2, maximum: 1)) {
            try ScalarImageSequence(frames: [frame, frame], maximumFrameCount: 1)
        }
        #expect(throws: ImagingContractError.duplicateImageFrameIdentity) {
            try ScalarImageSequence(frames: [frame, frame], maximumFrameCount: 2)
        }
        for time in [-1, Double.infinity, Double.nan] {
            #expect(throws: ImagingContractError.invalidImageFrameTime) {
                try ScalarImageFrame(identity: identity(1), plane: plane, timeOffsetSeconds: time)
            }
        }
        let zero = try ScalarImageFrame(identity: identity(1), plane: plane, timeOffsetSeconds: 0)
        let negativeZero = try ScalarImageFrame(identity: identity(1), plane: plane, timeOffsetSeconds: -0.0)
        #expect(zero.contentIdentity == negativeZero.contentIdentity)
        #expect(zero.contentIdentity != frame.contentIdentity)
    }

    private func identity(_ value: UInt8) throws -> VoxeliaOpaqueIdentity {
        VoxeliaOpaqueIdentity(domain: try VoxeliaDigestDomain("voxelia.validation.image-contract.v1"),
                             canonicalPayload: [value])
    }

    private func replacing(
        _ source: NativeScalarVolume, calibration: LinearCalibration,
        sourceIdentity: VoxeliaOpaqueIdentity
    ) throws -> NativeScalarVolume {
        try NativeScalarVolume(storage: source.storage, layout: source.layout,
            byteOrder: source.byteOrder, significantBits: source.significantBits,
            calibration: calibration, polarity: source.polarity, geometry: source.geometry,
            sourceIdentity: sourceIdentity, storedValueExclusion: source.storedValueExclusion)
    }
}
