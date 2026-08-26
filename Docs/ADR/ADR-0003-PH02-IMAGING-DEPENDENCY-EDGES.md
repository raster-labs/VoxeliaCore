# ADR-0003: PH-02 Imaging dependency edges

Status: proposed for PH-02 qualification

## Decision

`VoxeliaImaging` will directly depend on `VoxeliaExecution`, `VoxeliaStorage`,
`VoxeliaCore` and `VoxeliaSpatial`.

The provisional PH-00 edge to Execution remains. The three added direct edges
are required because Imaging owns the semantic composition of Storage-owned
immutable bytes, Core-owned identities and Spatial-owned generic geometry.
Swift target imports must be explicit and must not rely on transitive module
visibility.

## Constraints

- The graph remains acyclic and contains no external package dependency.
- Storage does not acquire Imaging or Spatial meaning.
- Spatial remains independent of storage and imaging.
- Imaging remains domain-neutral and cannot import Medical, DICOM, UI,
  renderer, VTK, legacy-engine or Validation modules.
- The graph change is admitted only with PH-02 conformance and the later phase
  acceptance record.
