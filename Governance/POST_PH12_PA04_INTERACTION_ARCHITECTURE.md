<!-- SPDX-License-Identifier: MIT -->

# PA-04 Core interaction transaction architecture

This append-only decision record binds the renderer-neutral interaction
increment authorized by the final-architecture entry sealed at SHA-256
`12aea35ac764a797085125d88f863303e1a4fbe5b1bb5c6bca1c53cbedaad174`.

`InteractionTransactionSession` is an actor-isolated, bounded state machine.
An open idle session may begin one gesture. Updates replace the current intent
with the next revision and make earlier revisions stale. Ending the gesture
atomically moves the exact final intent and its immutable camera, viewport and
transfer function into one settled handoff. Cancelling produces no handoff.
The next begin advances the gesture epoch and invalidates prior terminal
authority. Close is idempotent and terminal; it suppresses an active intent or
an unconsumed settled handoff and every later mutation refuses `sessionClosed`.

The render-policy bridge is owned here. Its identity is derived only from the
interaction session, gesture and epoch, so every update revision of one gesture
uses the same `RenderPolicyInteractionIdentity`; a new epoch receives a new
identity. Application code must not reproduce or substitute this mapping.

The actor retains only the active intent, the latest settled handoff or
cancellation, the last epoch and the terminal closure. It does not publish an
event stream or retain unbounded gesture history.

UI gesture recognition, application policy, renderer selection, Medical and
DICOM meaning, Metal residency, render-session execution and runtime fallback
are outside this increment. The permanently deleted `Raster-Lab/Voxelia`
repository remains provenance-only and is prohibited as source, dependency,
fallback, mirror or rollback input.
