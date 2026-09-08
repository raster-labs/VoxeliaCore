// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCore
import VoxeliaImaging
import VoxeliaSpatial

@Suite("Shared scalar sampling")
struct ScalarVolumeSamplerTests {
    @Test("tensor interpolation reproduces an independent multilinear polynomial")
    func multilinearPolynomial() throws {
        func polynomial(_ x: Double, _ y: Double, _ z: Double) -> Double {
            3 + 2*x + 4*y + 8*z + 6*x*y + 10*y*z + 12*x*z + 16*x*y*z
        }
        var values = [UInt8]()
        for z in 0...1 {
            for y in 0...1 {
                for x in 0...1 { values.append(UInt8(polynomial(Double(x), Double(y), Double(z)))) }
            }
        }
        let sampler = try ScalarVolumeSampler(volume: PH03Fixture.volume(dimensions: (2, 2, 2), values: values))
        for z in 0...8 {
            for y in 0...8 {
                for x in 0...8 {
                    let px = Double(x)/8, py = Double(y)/8, pz = Double(z)/8
                    let sample = try #require(try sampler.sample(at: .init(x: px, y: py, z: pz),
                                                            interpolation: .linear, values: .stored))
                    #expect(sample.value == polynomial(px, py, pz))
                    #expect(sample.coverage == 1)
                }
            }
        }
    }

    @Test("both interpolation modes honor exact physical support and singleton axes")
    func supportAndNearestTies() throws {
        let sampler = try ScalarVolumeSampler(volume: PH03Fixture.volume(dimensions: (2, 1, 1), values: [10, 30]))
        for mode in [ScalarInterpolation.nearest, .linear] {
            for (x, expected) in [(-0.5, 10.0), (1.5, 30.0)] {
                #expect(try sampler.sample(at: .init(x: x, y: -0.5, z: 0.5), interpolation: mode,
                                           values: .stored)?.value == expected)
            }
            for position in [try ScalarSamplingPosition(x: (-0.5).nextDown, y: 0, z: 0),
                             try .init(x: 1.5.nextUp, y: 0, z: 0),
                             try .init(x: 0, y: 0.5.nextUp, z: 0),
                             try .init(x: 0, y: 0, z: (-0.5).nextDown)] {
                #expect(try sampler.sample(at: position, interpolation: mode, values: .stored) == nil)
            }
        }
        #expect(try sampler.sample(at: .init(x: 0.5.nextDown, y: 0, z: 0), interpolation: .nearest,
                                   values: .stored)?.value == 10)
        #expect(try sampler.sample(at: .init(x: 0.5, y: 0, z: 0), interpolation: .nearest,
                                   values: .stored)?.value == 30)
        #expect(try sampler.sample(at: .init(x: 0.5, y: 0, z: 0), interpolation: .linear,
                                   values: .stored)?.value == 20)
    }

    @Test("nonlinear value mapping precedes reconstruction and does not apply calibration twice")
    func transformOrdering() throws {
        let source = try PH03Fixture.volume(dimensions: (2, 1, 1), values: [0, 2])
        let volume = try replacing(source, calibration: LinearCalibration(slope: -2, intercept: 7))
        let sampler = try ScalarVolumeSampler(volume: volume)
        let pipeline = try valuePipeline(values: [0, 1, 4])
        let middle = try ScalarSamplingPosition(x: 0.5, y: 0, z: 0)
        #expect(try sampler.sample(at: middle, interpolation: .linear, values: .stored)?.value == 1)
        #expect(try sampler.sample(at: middle, interpolation: .linear, values: .calibrated)?.value == 5)
        // 0.5*(0²) + 0.5*(2²) = 2, whereas squaring the reconstructed value gives 1.
        #expect(try sampler.sample(at: middle, interpolation: .linear, values: .pipeline(pipeline))?.value == 2)
        #expect(try sampler.sample(at: middle, interpolation: .nearest, values: .pipeline(pipeline))?.value == 4)
        #expect(try volume.storedInteger(x: 1, y: 0, z: 0) == 2)
    }

    @Test("source and pipeline exclusions remove contributors before transformation")
    func exclusionCoverage() throws {
        let source = try PH03Fixture.volume(dimensions: (2, 2, 1), values: [0, 1, 2, 3],
            storedValueExclusion: ScalarStoredValueExclusion(inclusiveLowerBound: 3, upperBound: 3))
        let sampler = try ScalarVolumeSampler(volume: source)
        let pipeline = try valuePipeline(values: [0, 1, 4, 9],
            exclusion: ScalarStoredValueExclusion(inclusiveLowerBound: 0, upperBound: 0))
        let sample = try #require(try sampler.sample(at: .init(x: 0.5, y: 0.5, z: 0),
                                                interpolation: .linear, values: .pipeline(pipeline)))
        #expect(sample.value == 2.5 && sample.coverage == 0.5)
        for mode in [ScalarInterpolation.nearest, .linear] {
            #expect(try sampler.sample(at: .init(x: 0, y: 0, z: 0), interpolation: mode,
                                       values: .pipeline(pipeline)) == nil)
            #expect(try sampler.sample(at: .init(x: 1, y: 1, z: 0), interpolation: mode,
                                       values: .pipeline(pipeline)) == nil)
            // Zero-weight excluded corners have no effect at an included centre.
            let exact = try #require(try sampler.sample(at: .init(x: 1, y: 0, z: 0), interpolation: mode,
                                                    values: .pipeline(pipeline)))
            #expect(exact.value == 1 && exact.coverage == 1)
        }
    }

    @Test("world probes invert rotated anisotropic geometry without presentation polarity")
    func worldGeometry() throws {
        let source = try PH03Fixture.volume(dimensions: (2, 2, 2), values: [0, 2, 4, 6, 8, 10, 12, 14])
        let geometry = try VoxelCenterGeometry(dimensions: source.layout.dimensions,
            origin: .init(x: 10, y: 20, z: 30), xDirection: .init(x: 0, y: 1, z: 0),
            yDirection: .init(x: -1, y: 0, z: 0), zDirection: .init(x: 0, y: 0, z: 1),
            spacing: .init(x: 3, y: 2, z: 4), requiring: .rightHanded)
        let volume = try replacing(source, calibration: .init(slope: -2, intercept: 7), geometry: geometry)
        let sampler = try ScalarVolumeSampler(volume: volume)
        let point = try FinitePoint3D(x: 9, y: 21.5, z: 32)
        let index = try sampler.voxelIndex(ofWorldPoint: point)
        #expect(abs(index.x - 0.5) < 1e-14 && abs(index.y - 0.5) < 1e-14 && abs(index.z - 0.5) < 1e-14)
        let sample = try #require(try sampler.sample(atWorldPoint: point, interpolation: .linear, values: .calibrated))
        #expect(abs(sample.value + 7) < 1e-12)
        #expect(sample.coverage == 1)
    }

    @Test("invalid coordinates, scalar interpretation and overflow refuse explicitly")
    func admission() throws {
        for value in [Double.nan, .infinity, -.infinity] {
            #expect(throws: ImagingContractError.nonFiniteSamplingCoordinate) {
                try ScalarSamplingPosition(x: 0, y: value, z: 0)
            }
        }
        let source = try PH03Fixture.volume(dimensions: (1, 1, 1), values: [2])
        #expect(throws: ImagingContractError.indexOutOfBounds(axis: .component, index: 1, upperBound: 1)) {
            try ScalarVolumeSampler(volume: source, component: 1)
        }
        #expect(throws: ImagingContractError.samplingComponentInterpretationUnsupported) {
            try ScalarVolumeSampler(volume: PH03Fixture.volume(dimensions: (1, 1, 1), values: [2], interpretation: .label))
        }
        let sampler = try ScalarVolumeSampler(volume: replacing(source,
            calibration: .init(slope: Double.greatestFiniteMagnitude, intercept: 0)))
        #expect(throws: ImagingContractError.nonFiniteCalibratedValue) {
            try sampler.sample(at: .init(x: 0, y: 0, z: 0), interpolation: .linear, values: .calibrated)
        }
    }

    private func replacing(_ source: NativeScalarVolume, calibration: LinearCalibration,
                           geometry: VoxelCenterGeometry? = nil) throws -> NativeScalarVolume {
        try NativeScalarVolume(storage: source.storage, layout: source.layout, byteOrder: source.byteOrder,
            significantBits: source.significantBits, calibration: calibration, polarity: .lowValuesBright,
            geometry: geometry ?? source.geometry, sourceIdentity: source.sourceIdentity,
            storedValueExclusion: source.storedValueExclusion)
    }

    private func valuePipeline(values: [Double], exclusion: ScalarStoredValueExclusion = .none) throws -> ScalarValuePipeline {
        let identity = try ScalarValueDomainIdentity(opaqueIdentity: .init(
            domain: VoxeliaDigestDomain("voxelia.validation.sampling.v1"), canonicalPayload: [1]))
        let domain = try ScalarValueDomainDescriptor(identity: identity, unit: nil, provenance: nil)
        return try ScalarValuePipeline(inputDomain: domain, outputDomain: domain,
            transform: .lookupTable(.init(inputOrigin: 0, inputStep: 1, values: values, interpolation: .linear)),
            storedValueExclusion: exclusion)
    }
}
