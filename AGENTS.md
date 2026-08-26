# VoxeliaCore PH-00 agent instructions

## Authority

- Follow explicit user instructions and the accepted Voxelia four-repository
  blueprint identified by `Docs/CONTROLLED_INPUT.json`.
- Work only within this repository unless the user expressly changes scope.
- Preserve unrelated work and inspect `git status` before editing.
- Do not merge, tag, release, push, change repository settings or begin PH-01
  without the distinct human authorisations required by the blueprint.

## PH-00 boundary

- This branch may establish governance, package topology, internal compile
  markers, tests and local conformance tooling only.
- Do not implement a production algorithm, renderer, storage engine, codec,
  shader, public semantic API or application integration.
- Keep the twelve production targets and their dependencies exactly equal to
  `Governance/DEPENDENCY_ALLOWLIST.json`.
- Do not add an umbrella `Voxelia` product or an external package dependency.
- Keep `VoxeliaCompression` boundary-only and `VoxeliaPhotorealistic` deferred.

## Architecture boundaries

- Keep Core domain-neutral: no Medical, anatomy, DICOM, application, workflow,
  PACS, persistence, UI or product-claim semantics.
- Never depend on VoxeliaMedical, DICOMAdapter, DICOMKit, VoxeliaValidation,
  legacy Voxelia, RasterOneImage, OneRender, OneRenderV2, OneVoxeliaRender or
  VTK from a manifest, source, test or runtime graph.
- Do not import SwiftUI, AppKit or UIKit in a published target, and do not add a
  public per-frame observation surface.
- Every new Swift source begins with `// SPDX-License-Identifier: MIT`, uses
  Swift 6 concurrency rules and carries the Apple-OS and ARM64 compile guards
  while the PH-00 marker-only scaffold is active.

## Evidence and privacy

- Follow `PRIVACY.md` without exception. Masking or de-identification does not
  permit patient-derived material to enter this repository or its evidence.
- Canonical tests use only independently generated synthetic values.
- Record reuse proposals in `Governance/REUSE_LEDGER.json`; never copy legacy,
  OneRender or OneRenderV2 source automatically.
- Treat CPU or analytic truth as the future correctness foundation. Existing
  renderers and VTK are corroborating evidence only, never automatic fallbacks.

## Local verification

Use the narrowest relevant gate during editing and `./Scripts/verify.sh` for a
complete PH-00 Core check. Generated machine-readable results belong only under
`.build/ph00` and must not be committed.
