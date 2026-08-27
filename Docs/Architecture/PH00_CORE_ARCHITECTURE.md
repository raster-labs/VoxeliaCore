# PH-00 Core Architecture

Status: foundation scaffold, not accepted and not released.

This document records the `VoxeliaCore` portion of accepted blueprint
`VOXELIA-BP-4REPO-001` v0.2.0. It authorises topology and governance only. The
PH-00 source targets contain internal compile markers, not production APIs or
capabilities.

## Target ownership and dependency graph

| Target | PH-00 responsibility | Direct internal dependencies |
|---|---|---|
| `VoxeliaSpatial` | Generic frames, transforms and spatial primitives | None |
| `VoxeliaCore` | Identity, units, versions, provenance, capabilities and common values | `VoxeliaSpatial` |
| `VoxeliaStorage` | Storage descriptions, ownership, residency and byte budgets | `VoxeliaCore` |
| `VoxeliaExecution` | Operations, scheduling, cancellation and backend selection | `VoxeliaStorage` |
| `VoxeliaImaging` | Domain-neutral image, scalar-field and volume semantics | `VoxeliaExecution` |
| `VoxeliaCompression` | Compression boundary only; no codec | `VoxeliaCore` |
| `VoxeliaGeometry` | Mesh, surface and geometric primitives | `VoxeliaCore`, `VoxeliaSpatial` |
| `VoxeliaRendering` | Scene, camera, requests, results and presentation semantics | `VoxeliaImaging`, `VoxeliaGeometry` |
| `VoxeliaInteraction` | Domain-neutral interaction intents and state | `VoxeliaRendering` |
| `VoxeliaCPU` | Future deterministic references; none implemented in PH-00 | `VoxeliaImaging`, `VoxeliaGeometry`, `VoxeliaExecution` |
| `VoxeliaMetal` | Future Metal implementations behind contracts; none implemented in PH-00 | `VoxeliaExecution`, `VoxeliaRendering` |
| `VoxeliaPhotorealistic` | Deferred empty renderer skeleton | `VoxeliaCore`, `VoxeliaRendering` |

`Governance/DEPENDENCY_ALLOWLIST.json` is the machine-readable closed graph.
No unlisted production edge, external dependency or umbrella `Voxelia` product
is admitted during PH-00.

The historical PH-00 table records the initial graph. PH-04 ADR-0005 adds
explicit `VoxeliaRendering` edges to `VoxeliaCore`, `VoxeliaSpatial`, and
`VoxeliaStorage`; the current machine-readable allowlist is authoritative for
the accepted phase lineage.

## Layer boundaries

Core is domain-neutral. Generic affine frames and handedness belong to
`VoxeliaSpatial`; anatomical direction meaning belongs to VoxeliaMedical;
DICOM attribute interpretation belongs to DICOMAdapter. Application workflow,
UI, persistence, PACS, deployment and product claims remain outside all Core
targets.

Production targets cannot depend on VoxeliaValidation or its test support.
Legacy Voxelia, OneRender, OneRenderV2, OneVoxeliaRender and VTK remain offline
evidence. No existing renderer is a runtime fallback or correctness oracle.

## Renderer authority

`Governance/RENDERER_OWNERSHIP_CARDS.json` assigns exclusive contract ownership
before implementation. The separation is binding:

- `VoxeliaRendering` owns semantic render policy and presentation contracts;
- `VoxeliaExecution` owns session ordering, generations and cancellation;
- `VoxeliaStorage` owns resource and budget contracts;
- `VoxeliaMetal` will implement device resources, presentation and the singular
  precompiled shader artifact authority; and
- `VoxeliaCore` owns bounded PHI-free production telemetry vocabulary while
  VoxeliaValidation owns qualification drivers and verdicts.

## Platform and language boundary

The package uses Swift tools 6.2, Swift 6 language mode and strict memory
safety. It declares macOS 15, iOS 18, tvOS 18 and visionOS 2. Every production
target refuses non-Apple operating systems and non-ARM64 compilation because a
SwiftPM platform declaration does not exclude Intel.

## PH-00 exit boundary

Successful local build and conformance results establish only that this
scaffold matches its stated topology. They do not authorise merge, tag, release
or PH-01. Those actions remain blocked on the portfolio-level human gate and
subsequent replay and signature checks.
