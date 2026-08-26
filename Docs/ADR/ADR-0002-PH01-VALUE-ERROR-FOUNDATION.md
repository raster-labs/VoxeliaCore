# ADR-0002: PH-01 generic value and refusal foundation

- Status: accepted for PH-01 implementation
- Release train: `PH01-2026-08-27-core-values-001`
- Entry evidence: accepted PH-00 attestation SHA-256
  `e3b1aa78da8ef3b9f116eaab0b8bb6f6dce85914c479701320aef990578323ed`

## Decision

PH-01 introduces public semantics only in `VoxeliaSpatial` and `VoxeliaCore`.
Spatial owns generic finite points, vectors, unit directions, affine transforms,
orthonormal Cartesian frames and explicit handedness. Core owns canonical
SHA-256 encoding, opaque identity, checked arithmetic and the stable refusal
registry. Volume, rendering, execution, storage, Medical and DICOM behaviour
remain outside PH-01.

Canonical digests use a fresh Voxelia v1 encoding: a fixed protocol prefix,
validated domain record, explicit type tags, UInt64 little-endian record
lengths, little-endian fixed-width numbers, finite IEEE-754 binary64 values,
and positive-zero canonicalization. Arbitrary memory layouts are never hashed.

Stable refusals use fresh `VOX-SPA-*` and `VOX-COR-*` identities with explicit
`safety` or `operational` severity. Exhaustive typed switches, not reflection,
bind every PH-01 error case to one immutable code. Codes from OneRenderV2 are
not reused.

## Controlled knowledge review

The following source items were read at their pinned commits as design and
defect evidence only:

| Source item | Blob | Content SHA-256 | Admitted lesson |
|---|---|---|---|
| OneRender `LPSGeometry.swift` | `8d010adb7339465a45319923b2698b53c8849480` | `225d1afbd80eff9500fcad1e13b86cbc003440c39970d3919312ebe2f72bb950` | finite values, affine validation, residual and condition gates |
| OneRender `RasterVizIdentity.swift` | `9f475566a3281f7d7f06ef51d7d130ff1ca6cdb4` | `70f4227e35c77037e6d45b04c286d2adf0d6b41a032e26cbb40fc90d7431a7ad` | type-delimited canonical digest concepts |
| OneRenderV2 `RenderRefusalIdentity.swift` | `fbe3da06ff51cc880068cc1f659024dba9db1331` | `98cae42b977af20db496f613e4a141f978c8e9f9a144c9204ff42540251bcb5b` | stable refusal identity, severity and completeness obligation |

No declaration, error code, medical name, test, or implementation is copied.
The new contracts remove patient-coordinate terminology from Core, admit
explicit generic handedness, use a new canonical encoding and allocate a new
refusal namespace.

## Consequences

- `VoxeliaSpatial` remains dependency-free and therefore publishes typed
  spatial construction errors without importing Core.
- `VoxeliaCore`, which depends on `VoxeliaSpatial`, owns the programme refusal
  registry and exhaustively maps both Core and Spatial errors.
- PH-02 may build native scalar volume and voxel-centre geometry on these
  values, but PH-01 itself contains no imaging storage or renderer capability.
