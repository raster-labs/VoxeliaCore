# ADR-0001 — PH-00 Core Topology and Empty Capability Boundary

| Field | Value |
|---|---|
| Status | Provisional implementation of an accepted blueprint; pending PH-00 exit |
| Date | 26 August 2026 |
| Blueprint | `VOXELIA-BP-4REPO-001` v0.2.0 |
| Scope | `Raster-Lab/VoxeliaCore` PH-00 only |

## Context

The legacy Voxelia package demonstrated useful module boundaries but combined
responsibilities that the four-repository programme now separates. OneRender
and OneRenderV2 add valuable session, policy, resource, presentation and
verification lessons, yet their runtime graphs and source are not dependencies
of the new programme.

PH-00 needs a compilable package topology without prematurely declaring a
scientific, rendering or medical API production-ready.

## Decision

Adopt the twelve explicit products and closed target dependency graph recorded
in `Governance/DEPENDENCY_ALLOWLIST.json`.

- Do not expose an umbrella `Voxelia` product.
- Declare no external package dependency.
- Compile internal markers only; create no public semantic declaration.
- Keep `VoxeliaCompression` boundary-only and codec-free.
- Keep `VoxeliaPhotorealistic` deferred.
- Compile only for the four declared Apple OS families on ARM64.
- Enforce the topology, public-surface prohibition and governance registries
  with local machine-readable gates.

## Consequences

The module names remain intentionally compatible with the accepted future
architecture but collide with legacy Voxelia names. Old and new Voxelia cannot
coexist in a consumer graph. Any consumer migration must be an atomic,
separately authorised post-PH-12 change.

No renderer behaviour, codec, shader, oracle, fallback, UI integration or
diagnostic claim exists as a result of this decision. Future API admission
requires contract ownership, reuse/licence adjudication, tests and the relevant
phase authorisation.

## Rejected alternatives

- One package containing Medical, DICOM and Validation was rejected because it
  recreates the legacy ownership problem.
- A fifth shared-contract repository was rejected because neutral contracts
  have explicit Core owners.
- An umbrella product was rejected until PH-12 compatibility review.
- Copying OneRender, OneRenderV2 or legacy Voxelia code was rejected because
  PH-00 records knowledge disposition rather than implementing behaviour.
- Runtime shader compilation and silent renderer fallbacks were rejected as
  incompatible with the accepted renderer authority and failure model.

## Verification

`./Scripts/verify.sh` runs the local lint, graph/source conformance, conformance
self-tests, Swift build and Swift tests and writes machine-readable results to
`.build/ph00`. A passing local result is not PH-00 human acceptance.
