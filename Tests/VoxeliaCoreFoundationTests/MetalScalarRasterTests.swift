// SPDX-License-Identifier: MIT

import Testing
import VoxeliaCPU
import VoxeliaCore
import VoxeliaExecution
import VoxeliaImaging
@testable import VoxeliaMetal
import VoxeliaRendering
import VoxeliaSpatial
import VoxeliaStorage

@Suite("General raster execution in the shared Metal path", .serialized)
struct MetalScalarRasterTests {
  @Test("curved rows match independent ramps and CPU output for both interpolators and every reducer")
  func analyticRows() async throws {
    var values = [UInt8]()
    for z in 0..<3 { for y in 0..<3 { for x in 0..<3 { values.append(UInt8(x + 10*y + 100*z)) } } }
    let base = try PH03Fixture.volume(dimensions: (3,3,3), values: values)
    let volume = try NativeScalarVolume(storage: base.storage, layout: base.layout, byteOrder: base.byteOrder,
      significantBits: base.significantBits, calibration: .init(slope: -2, intercept: 500), polarity: base.polarity,
      geometry: base.geometry, sourceIdentity: base.sourceIdentity)
    let frames = try [
      CartesianFrame3D(origin: .init(x:0.25,y:0.25,z:1), xAxis: .init(x:0.6,y:0.8,z:0),
        yAxis: .init(x:-0.8,y:0.6,z:0), zAxis: .init(x:0,y:0,z:1)),
      CartesianFrame3D(origin: .init(x:1,y:1,z:0.25), xAxis: .init(x:0,y:0,z:1),
        yAxis: .init(x:1,y:0,z:0), zAxis: .init(x:0,y:1,z:0)),
      frame(10,0,0),
    ]
    let executor = try MetalVolumeExecutor()
    for interpolation in [ScalarInterpolation.nearest, .linear] {
      for reduction in [ScalarSampleReduction.maximum, .minimum, .mean] {
        let request = try request(volume, frames: frames, columns: 5, spacing: 0.25,
          interpolation: interpolation, values: .calibrated, reduction: reduction,
          depth: .init(firstOffset:-0.5,lastOffset:0.5,sampleCount:3), windowWidth:500)
        let observed = try await compare(executor, request)
        for row in 0..<2 {
          for column in 0..<5 {
            var samples = [Double]()
            for offset in [-0.5, 0, 0.5] {
              var x = row == 0 ? 0.25 + Double(column)*0.15 : 1
              var y = row == 0 ? 0.25 + Double(column)*0.2 : 1 + offset
              var z = row == 0 ? 1 + offset : 0.25 + Double(column)*0.25
              if interpolation == .nearest { x = (x+0.5).rounded(.down); y = (y+0.5).rounded(.down); z = (z+0.5).rounded(.down) }
              samples.append((500-2*(x+10*y+100*z))/500)
            }
            let expected: Double
            switch reduction {
            case .maximum: expected = try #require(samples.max())
            case .minimum: expected = try #require(samples.min())
            case .mean: expected = samples.reduce(0,+)/3
            }
            let index = (row*5+column)*4
            #expect(abs(observed[index]-expected) < 1e-5)
            #expect(observed[index+3] == 1)
          }
        }
        #expect(Array(observed[40..<60]) == Array(repeating: 0, count: 20))
      }
    }
  }

  @Test("row packets respect translated oblique anisotropic and reflected source transforms")
  func transformedSources() async throws {
    var values = [UInt8]()
    for z in 0..<3 { for y in 0..<3 { for x in 0..<3 { values.append(UInt8(x+10*y+100*z)) } } }
    let original = try PH03Fixture.volume(dimensions:(3,3,3),values:values)
    let executor = try MetalVolumeExecutor()
    for sign in [-1.0,1.0] {
      let geometry = try VoxelCenterGeometry(dimensions:original.layout.dimensions,origin:.init(x:100,y:-200,z:30),
        xDirection:.init(x:0.6*sign,y:0.8*sign,z:0),yDirection:.init(x:-0.8,y:0.6,z:0),
        zDirection:.init(x:0,y:0,z:1),spacing:.init(x:2,y:3,z:4))
      let volume = try NativeScalarVolume(storage:original.storage,layout:original.layout,byteOrder:original.byteOrder,
        significantBits:original.significantBits,calibration:.identity,polarity:original.polarity,
        geometry:geometry,sourceIdentity:original.sourceIdentity)
      let origins = try [FinitePoint3D(x:0.75,y:0.75,z:1.1),.init(x:1.1,y:0.7,z:0.9)]
      var frames = [CartesianFrame3D]()
      for row in 0..<2 {
        let x = row == 0 ? geometry.frame.xAxis : geometry.frame.yAxis
        let z = geometry.frame.zAxis
        let y = try UnitVector3D(x:z.y*x.z-z.z*x.y,y:z.z*x.x-z.x*x.z,z:z.x*x.y-z.y*x.x)
        frames.append(try .init(origin:geometry.indexToWorld.transform(origins[row]),xAxis:x,yAxis:y,zAxis:z))
      }
      for interpolation in [ScalarInterpolation.nearest,.linear] {
        for reduction in [ScalarSampleReduction.maximum,.minimum,.mean] {
          let request = try request(volume,frames:frames,columns:3,spacing:0.5,interpolation:interpolation,
            reduction:reduction,depth:.init(firstOffset:-0.5,lastOffset:0.5,sampleCount:3))
          let output = try await compare(executor,request)
          for row in 0..<2 {
            for column in 0..<3 {
              var samples = [Double]()
              for depth in [-0.5,0,0.5] {
                var x = origins[row].x + (row == 0 ? Double(column)*0.25 : 0)
                var y = origins[row].y + (row == 1 ? Double(column)/6 : 0)
                var z = origins[row].z + depth/4
                if interpolation == .nearest { x = (x+0.5).rounded(.down); y = (y+0.5).rounded(.down); z = (z+0.5).rounded(.down) }
                samples.append((x+10*y+100*z)/255)
              }
              let expected: Double
              switch reduction {
              case .maximum: expected = try #require(samples.max())
              case .minimum: expected = try #require(samples.min())
              case .mean: expected = samples.reduce(0,+)/3
              }
              #expect(abs(output[(row*3+column)*4]-expected) < 1e-5)
            }
          }
        }
      }
    }
  }

  @Test("independent rotated masks follow every row origin and cannot revive missing scalar output")
  func independentMasks() async throws {
    let scalar = try PH03Fixture.volume(dimensions: .init(x:3,y:3,z:1), values: Array(repeating:1,count:9),
      origin: .init(x:0,y:-1,z:0))
    let maskBase = try PH03Fixture.volume(dimensions:(2,2,1),values:[1,1,1,1])
    let maskGeometry = try VoxelCenterGeometry(dimensions: maskBase.layout.dimensions, origin: .init(x:1,y:0,z:0),
      xDirection: .init(x:0,y:1,z:0),yDirection: .init(x:-1,y:0,z:0),zDirection:.init(x:0,y:0,z:1),
      spacing:.init(x:1,y:2,z:1))
    let maskVolume = try NativeScalarVolume(storage:maskBase.storage,layout:maskBase.layout,byteOrder:maskBase.byteOrder,
      significantBits:maskBase.significantBits,calibration:.identity,polarity:maskBase.polarity,
      geometry:maskGeometry,sourceIdentity:maskBase.sourceIdentity)
    let frames = try [frame(0,0,0),frame(0,1,0),frame(0,-1,0),frame(10,0,0)]
    let executor = try MetalVolumeExecutor()
    for outside in [false,true] {
      let selected = try PlaneMaskReferenceTests().selection(maskVolume,bits:[1],visible:0,outside:outside)
      let masking = try RenderPlaneMasking(selection:selected,depth:.init(firstOffset:0,lastOffset:0,sampleCount:1),reduction:.any)
      for interpolation in [ScalarInterpolation.nearest,.linear] {
        let request = try request(scalar,frames:frames,columns:3,spacing:0.5,interpolation:interpolation,
          masking:masking,windowWidth:2)
        let output = try await compare(executor,request)
        #expect(Array(output[0..<4]) == [0,0,0,0])
        #expect(Array(output[4..<12]) == [0.75,0.25,0.25,1,0.75,0.25,0.25,1])
        #expect(Array(output[12..<24]) == Array(repeating:0,count:12))
        let outsidePixel: [Double] = outside ? [0.5,0.5,0.5,1] : [0,0,0,0]
        #expect(Array(output[24..<36]) == outsidePixel+outsidePixel+outsidePixel)
        #expect(Array(output[36..<48]) == Array(repeating:0,count:12))
      }
    }
  }

  @Test("nonlinear pipelines, exclusions and RGB output share CPU stage order on row geometry")
  func valueAndDisplayPipelines() async throws {
    let scalar = try PH03Fixture.volume(dimensions:(1,1,3),values:[0,2,0])
    let descriptor = try ScalarValueDomainDescriptor(identity:.init(opaqueIdentity:identity("domain")),unit:nil,provenance:nil)
    let executor = try MetalVolumeExecutor()
    for excluded in [false,true] {
      let pipeline = try ScalarValuePipeline(inputDomain:descriptor,outputDomain:descriptor,
        transform:.lookupTable(.init(inputOrigin:0,inputStep:1,values:[0,1,4],interpolation:.linear)),
        storedValueExclusion:excluded ? .init(inclusiveLowerBound:0,upperBound:0) : .none)
      let base = try request(scalar,frames:[frame(0,0,0.5),frame(0,0,1.5)],columns:1,spacing:1,
        values:.pipeline(pipeline),windowWidth:4)
      let mapping = try ScalarPlaneRGBMapping(red:.init(mapping:.window(.init(centre:2,width:4,function:.linearExact))),
        green:.init(mapping:.window(.init(centre:4,width:8,function:.linearExact))),
        blue:.init(mapping:.window(.init(centre:8,width:16,function:.linearExact))))
      let request = try ScalarRasterRenderRequest(sampling:base.sampling,mapping:.rgb(mapping),mappingColorEncoding:.linearSRGB,
        coverage:.weightedCoverage,background:.init(red:0,green:0,blue:0,opacity:0),
        outputProfile:.linearPremultipliedRGBA64,outputIntent:.offscreenReadback)
      let output = try await compare(executor,request)
      let expected = [0.5,0.25,0.125,excluded ? 0.5 : 1]
      #expect(output == expected+expected)
    }
  }

  @Test("row packet bytes and sampling work are admitted before device allocation")
  func budgets() async throws {
    let scalar = try PH03Fixture.volume(dimensions:(1,1,1),values:[1])
    let request = try request(scalar,frames:Array(repeating:frame(0,0,0),count:100),columns:1,spacing:1)
    let plan = try MetalScalarPlanePlan(request:request,maximumSampleCount:100)
    #expect(plan.rowCoordinates?.vectorCount == 1000)
    #expect(plan.lengths[1] == (plan.vectors.count+1000)*16)
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger(maximum:16*1024)
    await #expect(throws: StorageContractError.self) {
      try await executor.executeScalarRasterFloat32(request:request,maximumSampleCount:100,ledger:ledger,
        reservationIdentity:.init(opaqueIdentity:identity("budget")))
    }
    #expect(await ledger.snapshot().residentBytes == 0)
    #expect(await ledger.snapshot().activeReservationCount == 0)
    await #expect(throws: ScalarPlaneContractError.sampleBudgetExceeded) {
      try await executor.executeScalarRasterFloat32(request:request,maximumSampleCount:99,ledger:ledger,
        reservationIdentity:.init(opaqueIdentity:identity("work")))
    }
  }

  @Test("one retained source serves one hundred exact row frames and releases on context close")
  @MainActor func retainedSourceAndRepeat() async throws {
    let volume = try PH03Fixture.volume(dimensions:(2,2,2),values:[0,30,60,90,120,150,180,210])
    let request = try request(volume,frames:[frame(0.25,0.25,0.25),frame(0.25,0.5,0.75)],columns:2,spacing:0.25)
    let context = try await MetalRenderContext(residencyIdentity:.init(opaqueIdentity:identity("owner")),
      ledgerIdentity:.init(opaqueIdentity:identity("context-ledger")),
      resourceBudget:.init(maximumResidentBytes:16*1024*1024,allocationGranularityBytes:16*1024))
    do {
      let handle = try await context.publishScalarFieldFloat32(request.sampling.field,values:.stored)
      var baseline: RenderReadback?
      for _ in 0..<100 {
        let output = try await context.executeScalarRasterFloat32(request:request,residentField:handle,
          maximumSampleCount:16,reservationIdentity:.init(opaqueIdentity:identity("resident-frame")))
        guard case .offscreenReadback(let image) = output.result.output else { throw MetalContractError.readbackValueInvalid }
        if let baseline { #expect(image == baseline) } else { baseline = image }
        #expect(output.residentField == handle)
        #expect(output.residentSourceAllocatedBytes > 0)
        let snapshot = await context.snapshot()
        #expect(snapshot.residency.lifetimePublicationCount == 1)
        #expect(snapshot.residency.activeUseCount == 0)
      }
      try await context.closeAndDrain()
      let snapshot = await context.snapshot()
      #expect(snapshot.resources.residentBytes == 0)
      #expect(snapshot.resources.cumulativeReservedBytes == snapshot.resources.cumulativeReleasedBytes)
      #expect(snapshot.inFlightSourceOperationCount == 0)
    } catch {
      _ = try? await context.closeAndDrain()
      throw error
    }
  }

  @Test("row failure after allocation and pre-cancelled work both release resources")
  @MainActor func faultAndCancellation() async throws {
    let volume = try PH03Fixture.volume(dimensions:(1,1,1),values:[1])
    let base = try request(volume,frames:[frame(0,0,0)],columns:1,spacing:1)
    let mapping = try ScalarDisplayPipeline(mapping:.lookupTable(.init(
      table:.init(inputOrigin:-1e20,inputStep:1e-30,values:[0,1],interpolation:.linear),outputRange:.normalized)))
    let failing = try ScalarRasterRenderRequest(sampling:base.sampling,displayPipeline:mapping,
      mappingColorEncoding:base.mappingColorEncoding,coverage:base.coverage,background:base.background,
      outputProfile:base.outputProfile,outputIntent:base.outputIntent)
    let executor = try MetalVolumeExecutor()
    let ledger = try ledger()
    await #expect(throws: MetalContractError.readbackValueInvalid) {
      try await executor.executeScalarRasterFloat32(request:failing,maximumSampleCount:1,ledger:ledger,
        reservationIdentity:.init(opaqueIdentity:identity("fault")))
    }
    let failed = await ledger.snapshot()
    #expect(failed.lifetimeReservationCount == 1)
    #expect(failed.residentBytes == 0 && failed.activeReservationCount == 0)
    #expect(failed.cumulativeReservedBytes == failed.cumulativeReleasedBytes)
    let task = Task { @MainActor in
      try await executor.executeScalarRasterFloat32(request:base,maximumSampleCount:1,ledger:ledger,
        reservationIdentity:.init(opaqueIdentity:identity("cancel")))
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    let cancelled = await ledger.snapshot()
    #expect(cancelled.lifetimeReservationCount == failed.lifetimeReservationCount)
    #expect(cancelled.residentBytes == 0 && cancelled.activeReservationCount == 0)
  }

  private func request(_ volume: NativeScalarVolume,frames:[CartesianFrame3D],columns:Int,spacing:Double,
    interpolation:ScalarInterpolation = .linear,values:ScalarSamplingValues = .stored,
    reduction:ScalarSampleReduction = .mean,depth:ScalarSamplingDepth? = nil,
    masking:RenderPlaneMasking? = nil,windowWidth:Double = 255) throws -> ScalarRasterRenderRequest {
    try .init(sampling:.init(field:.init(sourceVolume:volume),
      geometry:.rows(.init(frames:frames,columns:columns,columnSpacing:spacing,maximumRowCount:frames.count)),
      depth:depth ?? .init(firstOffset:0,lastOffset:0,sampleCount:1),interpolation:interpolation,values:values,reduction:reduction),
      displayMapping:.window(.init(centre:windowWidth/2,width:windowWidth,function:.linearExact)),
      mappingColorEncoding:.linearSRGB,coverage:.weightedCoverage,background:.init(red:0,green:0,blue:0,opacity:0),
      outputProfile:.linearPremultipliedRGBA64,outputIntent:.offscreenReadback,masking:masking)
  }
  private func frame(_ x:Double,_ y:Double,_ z:Double) throws -> CartesianFrame3D {
    try .init(origin:.init(x:x,y:y,z:z),xAxis:.init(x:1,y:0,z:0),yAxis:.init(x:0,y:1,z:0),zAxis:.init(x:0,y:0,z:1))
  }
  private func identity(_ name:String) throws -> VoxeliaOpaqueIdentity {
    .init(domain:try .init("voxelia.tests.scalar-raster.v1"),canonicalPayload:Array(name.utf8))
  }
  private func ledger(maximum:UInt64 = 16*1024*1024) throws -> BoundedResourceLedger {
    .init(ledgerIdentity:try .init(opaqueIdentity:identity("ledger")),
      budget:try .init(maximumResidentBytes:maximum,allocationGranularityBytes:16*1024))
  }
  private func components(_ readback:RenderReadback) throws -> [Double] {
    try stride(from:0,to:readback.storage.count,by:8).map { offset in
      var bits:UInt64 = 0
      for byte in 0..<8 { bits |= UInt64(try readback.storage.byte(at:offset+byte)) << (8*byte) }
      return Double(bitPattern:bits)
    }
  }
  private func compare(_ executor:MetalVolumeExecutor,_ request:ScalarRasterRenderRequest) async throws -> [Double] {
    let ledger = try ledger()
    let actual = try await executor.executeScalarRasterFloat32(request:request,maximumSampleCount:100_000,
      ledger:ledger,reservationIdentity:.init(opaqueIdentity:identity("frame")))
    let reference = try ReferenceScalarRasterRenderer.render(request,
      budget:.init(maximumPixelCount:10_000,maximumSampleCount:100_000,maximumWorkingBytes:1_000_000))
    guard case .offscreenReadback(let image) = actual.result.output else { throw MetalContractError.readbackValueInvalid }
    let observed = try components(image), expected = try components(reference.readback)
    #expect(observed.count == expected.count)
    #expect(zip(observed,expected).allSatisfy { abs($0-$1) < 1e-5 })
    #expect(actual.result.requestIdentity == request.contentIdentity)
    #expect(actual.result.sourceFieldIdentity == request.sampling.field.fieldIdentity)
    #expect(actual.actualAllocatedBytes <= actual.accountedResourceBytes)
    #expect(await ledger.snapshot().residentBytes == 0)
    #expect(await ledger.snapshot().cumulativeReservedBytes == ledger.snapshot().cumulativeReleasedBytes)
    return observed
  }
}
