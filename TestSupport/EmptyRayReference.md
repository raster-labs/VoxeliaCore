# Empty-ray numerical reference

This non-shipping macOS test fixture is the exact VoxeliaCore main artifact
at commit `7f49223ae08bf38e089525ed68e7fc52b06291dc`, from
`Sources/VoxeliaMetal/Resources/Metal/VoxeliaVolume-macos.metallib`.
SHA-256: `584b235ef18d8f81ba2590bda65ec775d6398d46432dda2f3761c2651ffa88a3`.
Its source is `Shaders/VoxeliaVolume.metal` at that commit, SHA-256
`7e49c74080eaf8bb492604c143ee37141be2f8b8f974de89de480e0605ee596d`.
The source and artifact are this project's MIT-licensed implementation; no
external code or study-derived material is used. Reproduce with that commit's
`Scripts/metal-artifact-replay.sh` macOS recipe (Xcode 26.2, Metal 3.2).
The package graph is unchanged and does not bundle this fixture into products.
Tests read it from the source checkout and verify its hash before use.

The conservative bounds use section-scoped safe floating-point semantics
([Apple Metal language specification](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf), sections 1.6.3 and 8). The pre-existing ray
arithmetic remains in its original scope. The numerical witness compares the
complete staged output to the frozen artifact, including opaque and translucent
synthetic volumes, exclusions, camera motion, and boundary cases.
