# VoxeliaCore

VoxeliaCore is the domain-neutral scientific and 3D foundation of the Voxelia
four-repository programme.

## Status

PH-00 release `v0.1.0` and the unversioned PH-01 value/error foundation are
accepted. The `codex/ph02-imaging-volume-contract` branch contains the locally
qualified PH-02 candidate: immutable
bounded storage and renderer-neutral native scalar volumes with exact integer
representation, component metadata, calibration, polarity, voxel-centre
geometry and content/source identity. Sampling, rendering, execution, Medical
and DICOM behaviour remain deferred to their ordered phases.

## Scope

The package topology exposes focused modules for spatial primitives, common
scientific values, storage, execution, domain-neutral imaging, geometry,
rendering, interaction, deterministic CPU references, Metal implementations,
compression boundaries and optional photorealistic rendering.

VoxeliaCore owns renderer-neutral identity, provenance, scientific data,
geometry, scene and bounded PHI-free production telemetry contracts. It does
not own medical or anatomical meaning, DICOM interpretation, application or
clinical workflow, UI, PACS, persistence, product claims or validation
orchestration.

The legacy umbrella product named `Voxelia` is not part of the PH-00 topology.
Legacy Voxelia and this new package must not coexist in one SwiftPM consumer
graph because their module names overlap.

The eight targets outside `VoxeliaSpatial`, `VoxeliaCore`, `VoxeliaStorage` and
`VoxeliaImaging` remain bounded scaffolds in PH-02. `VoxeliaCompression`
remains boundary-only and `VoxeliaPhotorealistic` remains deferred.

## Local verification

On an Apple Silicon Mac with the required Apple toolchain:

```bash
./Scripts/verify.sh
```

Individual `build`, `test`, `lint` and `conformance` targets are available in
the `Makefile`. Machine-readable local results are written beneath
`.build/ph02` and are not acceptance evidence by themselves.

## Controlled input

The architecture authority and its acceptance digest are recorded in
[`Docs/CONTROLLED_INPUT.json`](Docs/CONTROLLED_INPUT.json).

## Security and privacy

Report vulnerabilities through the private process in
[`SECURITY.md`](SECURITY.md). Patient-derived data and secrets are prohibited
by [`PRIVACY.md`](PRIVACY.md).

## Licence

VoxeliaCore is licensed under the [MIT License](LICENSE).
