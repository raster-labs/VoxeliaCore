# VoxeliaCore

VoxeliaCore is the domain-neutral scientific and 3D foundation of the Voxelia
four-repository programme.

## Status

PH-00 release `v0.1.0` and the unversioned PH-01 through PH-07 states are
accepted. The PH-08 renderer-neutral resource and performance-evidence
candidate is qualified at commit `a2206f6f28237326c4ccfd491f87f1178e220307`.
The `codex/ph08-metal-device-qualification` branch adds the bounded Metal path
needed for independent actual-device qualification; it is not an acceptance
claim.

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

`VoxeliaMetal` loads one digest-verified precompiled shader artifact for each
supported destination and exposes a renderer-neutral readback parallel-volume
executor. It reserves conservatively through `BoundedResourceLedger`, reports
descriptive CPU/GPU durations and produces linear premultiplied RGBA64
readback. Core can bind the readback to presentation intent, while actual
surface presentation, runtime shader compilation, device verdicts and product
thresholds remain outside Core. `VoxeliaCompression` remains boundary-only and
`VoxeliaPhotorealistic` remains deferred.

## Local verification

On an Apple Silicon Mac with the required Apple toolchain:

```bash
./Scripts/verify.sh
```

Individual `build`, `test`, `lint` and `conformance` targets are available in
the `Makefile`. Machine-readable local results are written beneath
`.build/ph08` and are not acceptance evidence by themselves.

## Controlled input

The architecture authority and its acceptance digest are recorded in
[`Docs/CONTROLLED_INPUT.json`](Docs/CONTROLLED_INPUT.json).

## Security and privacy

Report vulnerabilities through the private process in
[`SECURITY.md`](SECURITY.md). Patient-derived data and secrets are prohibited
by [`PRIVACY.md`](PRIVACY.md).

## Licence

VoxeliaCore is licensed under the [MIT License](LICENSE).
