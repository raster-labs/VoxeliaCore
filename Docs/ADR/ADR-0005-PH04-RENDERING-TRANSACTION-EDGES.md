<!-- SPDX-License-Identifier: MIT -->

# ADR-0005: PH-04 renderer-neutral transaction edges

Status: accepted for PH-04 implementation

## Decision

`VoxeliaRendering` directly imports the owners of the immutable values its public
transaction contains: `VoxeliaCore`, `VoxeliaSpatial`, `VoxeliaStorage`,
`VoxeliaImaging`, and `VoxeliaGeometry`. No renderer implementation is a
dependency of `VoxeliaRendering`.

The scene binds a native scalar volume, parallel camera, generic transfer
function, and linear background into one domain-separated content identity.
The request separately binds viewport, quality commitment, output profile, and
explicit presentation/readback intent. Pixel, per-ray sample, and total sample
ceilings are checked before work begins. The result must match that request
transactionally.

## Deferred boundaries

Backend choice, Metal resources, perspective projection, lighting, medical
presets, session generations, cancellation, cadence, interaction, and live
presentation authority are later phases. `presentationCompleted` is only a
renderer-neutral result shape; it grants no surface or scheduling authority.

## Controlled knowledge

OneRender and OneRenderV2 camera, scene, quality, result, request, and admission
concepts were reviewed at exact recorded commits. No source was copied. Generic
world coordinates, three-axis work bounds, explicit readback intent, and fresh
Voxelia identities correct the admitted concepts for this architecture.
