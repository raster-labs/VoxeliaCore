# ADR-0006: PH-09 consolidates accepted Core without runtime expansion

## Status

Accepted for PH-09 implementation.

## Context

PH-01 through PH-08 introduced the domain-neutral Core contracts and the
bounded Metal path. PH-09 is the final Core-owned programme phase before
Medical and DICOMAdapter work resumes. A new feature here would obscure whether
the accepted contracts compose and would make the acceptance boundary move.

## Decision

PH-09 freezes the exact Swift source and public-declaration inventory at the
accepted PH-08 Core commit. It adds governance, static audits and independently
authored synthetic cross-phase witnesses only. The twelve products and their
closed dependency graph remain unchanged. Compression remains boundary-only;
Interaction and Photorealistic remain deferred.

Independent qualification, actual-device replay and the acceptance verdict
remain owned by VoxeliaValidation and Programme authority. Passing local Core
gates is necessary but never an acceptance claim.

## Consequences

Any runtime or public API change is a failing PH-09 condition and requires a
separately governed phase decision. PH-09 can therefore identify integration
defects without silently broadening product, Medical, DICOM, UI or renderer
cutover scope.
