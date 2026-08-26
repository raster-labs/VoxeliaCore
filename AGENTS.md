# VoxeliaCore PH-01 agent instructions

## Authority and phase

- Follow the accepted `VOXELIA-BP-4REPO-001` v0.2.0 blueprint and
  `Docs/CONTROLLED_INPUT.json`.
- PH-00 release train `PH00-2026-08-26-candidate-004` is accepted under
  attestation SHA-256
  `e3b1aa78da8ef3b9f116eaab0b8bb6f6dce85914c479701320aef990578323ed`.
- Work on `codex/...` branches. Do not merge, tag or release PH-01 without its
  later phase acceptance.

## PH-01 boundary

- Public implementation is limited to generic values and errors in
  `VoxeliaSpatial` and `VoxeliaCore`.
- Keep the other ten production targets at their prior bounded scaffold state.
- Do not implement volume storage, imaging, rendering, execution, Metal,
  interaction, compression or photorealistic behaviour in PH-01.
- Preserve the twelve products, closed target graph, Swift 6 strict settings,
  four Apple platform declarations and zero external package dependencies.

## Architecture and evidence

- Core remains domain-neutral: no Medical, anatomy, DICOM, application,
  workflow, PACS, persistence, UI or product semantics.
- Never add OneRender, OneRenderV2, VTK, legacy Voxelia or Validation as a
  source, manifest or runtime dependency.
- Reuse requires an item-level ledger row. Concepts may be reimplemented; do
  not copy source or legacy error codes automatically.
- Patient-derived material, including masked or de-identified material, is
  prohibited. Tests use independently generated scalar values only.
- Every Swift source starts with the MIT SPDX identifier and retains the Apple
  OS and ARM64 compile guards.

## Verification

Run the narrowest gate while editing and `./Scripts/verify.sh` before proposing
the PH-01 candidate. Evidence is written only beneath ignored `.build/ph01`.
