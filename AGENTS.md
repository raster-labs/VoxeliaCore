# VoxeliaCore PH-08 agent instructions

## Authority and phase

- Follow the accepted `VOXELIA-BP-4REPO-001` v0.2.0 blueprint and
  `Docs/CONTROLLED_INPUT.json`.
- PH-00 release train `PH00-2026-08-26-candidate-004` is accepted under
  attestation SHA-256
  `e3b1aa78da8ef3b9f116eaab0b8bb6f6dce85914c479701320aef990578323ed`.
- PH-01 accepted state is bound by `Docs/CONTROLLED_INPUT.json`.
- PH-02 accepted state is bound by `Docs/CONTROLLED_INPUT.json`.
- PH-03 accepted state is bound by `Docs/CONTROLLED_INPUT.json`.
- PH-04 accepted state is bound by `Docs/CONTROLLED_INPUT.json`.
- PH-05 accepted state is bound by `Docs/CONTROLLED_INPUT.json`.
- PH-06 accepted state is bound by `Docs/CONTROLLED_INPUT.json`.
- PH-07 accepted state is bound by `Docs/CONTROLLED_INPUT.json`.
- Work on `codex/...` branches. Do not tag or release PH-08; it is an
  unversioned programme phase.

## PH-08 boundary

- Public implementation is limited to accepted PH-07 contracts plus exact
  resource-footprint accounting, bounded reservation authority, allocation and
  teardown evidence, and renderer-neutral descriptive duration distributions.
- Keep Compression, Interaction, Metal and Photorealistic at their prior
  bounded scaffold state.
- Do not publish task ownership, unbounded event streams, timers, display
  scheduling, performance verdicts, device claims, refinement, backend selection,
  Metal, UI gestures, lighting or medical contracts in PH-08.
- Preserve the twelve products, closed target graph, Swift 6 strict settings,
  four Apple platform declarations and zero external package dependencies.

## Architecture and evidence

- Core remains domain-neutral: no Medical, anatomy, DICOM, application,
  workflow, PACS, persistence, UI or product semantics.
- Never add OneRender, OneRenderV2, VTK, legacy Voxelia or Validation as a
  source, manifest or runtime dependency.
- Reuse requires an item-level ledger row. Concepts may be reimplemented; do
  not copy source or legacy error codes automatically. PH-08 item-level
  reviews are recorded in `Governance/REUSE_LEDGER.json`.
- Patient-derived material, including masked or de-identified material, is
  prohibited. Tests use independently generated scalar values only.
- Every Swift source starts with the MIT SPDX identifier and retains the Apple
  OS and ARM64 compile guards.

## Verification

Run the narrowest gate while editing and `./Scripts/verify.sh` before proposing
the PH-08 candidate. Evidence is written only beneath ignored `.build/ph08`.
