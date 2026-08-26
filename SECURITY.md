# Security Policy

## Reporting a vulnerability

Do not open a public issue for an exploitable vulnerability. Use the
repository's private security-advisory channel when it is available. Until a
repository-specific contact is configured, use Raster Images' established
private security channel.

Include only sanitised information necessary to reproduce the problem:

- the affected commit or version;
- the affected Apple platform and ARM64 device class;
- minimal reproduction steps or a synthetic proof of concept;
- potential confidentiality, integrity, availability, scientific-correctness,
  concurrency, memory-safety or GPU impact; and
- a proposed mitigation, when known.

Never include credentials, private keys, patient-derived data, private dataset
identifiers, local dataset paths, production logs or unsanitised diagnostics.
The prohibitions in [`PRIVACY.md`](PRIVACY.md) apply to reports and attachments.

## Supported state

This PH-00 baseline contains no production implementation and has no supported
release. Supported versions and disclosure timelines will be stated when a
release is authorised.

## Coordinated disclosure

The project will validate a private report, assess affected revisions,
coordinate a correction and publish an advisory only when users can reasonably
remediate the issue. A vulnerability report does not authorise disclosure of
patient-derived or confidential material.
