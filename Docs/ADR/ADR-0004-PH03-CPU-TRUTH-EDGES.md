# ADR-0004: PH-03 deterministic CPU truth dependencies

Status: proposed for PH-03 qualification

## Decision

`VoxeliaGeometry` activates its existing direct dependencies on
`VoxeliaSpatial` and `VoxeliaCore`. `VoxeliaCPU` retains its provisional
Imaging, Geometry and Execution edges and adds direct dependencies on
`VoxeliaSpatial` and `VoxeliaCore`.

CPU names Spatial values in its public world-to-index sampling boundary and
uses Core's canonical digest authority for reference-image identities. Swift
module imports are explicit; transitive visibility is not relied upon.

PH-03 publishes oracle-specific transfer, image and march values. These do not
claim ownership of the general scene, camera, request or output policy that
belongs to `VoxeliaRendering` in PH-04.

## Sampling and truth laws

- Voxel centres are at integer indices; physical reconstruction support is the
  closed half-voxel box from `-0.5` through `dimension - 0.5`.
- Inside its half-voxel rim, the nearest edge centre is extended. Beyond that
  physical support sampling returns no value.
- Interior trilinear accumulation has a fixed z/y/x corner order.
- Transfer endpoints clamp, interior classifications interpolate linearly and
  non-finite scalars refuse.
- Front-to-back emission/absorption uses exact opacity correction for the
  actual length of every step, including the final partial step.
- March work is counted before execution and refuses when its explicit budget
  is exceeded. The oracle has no early termination, skipping or acceleration.
- Linear-light compositing precedes the sole IEC sRGB display boundary.

## Constraints

- The graph stays closed, acyclic and free of external packages.
- CPU has no dependency on Metal, Rendering, Medical, DICOM, VTK or an
  existing renderer.
- Analytic fixtures are independently generated and contain no patient-derived
  material.
