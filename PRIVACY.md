# Privacy, Patient-Data and Secrets Policy

This policy is fail-closed and applies to source, tests, documentation, issues,
reviews, logs, evidence and release material.

## Repository prohibition

Patient-derived data and patient-derived artefacts are prohibited from Git
trees and history, bundles, repository archives, build artefacts, release
packages, inner evidence payloads and attestation records. This prohibition
continues to apply when data has been masked, de-identified, anonymised or
aggregated.

Do not commit or publish DICOM objects, pixels, metadata, screenshots, overlays,
reports, presentation objects, content-derived digests or keyed identifiers,
dataset filenames or paths, patient-derived observations, metrics or logs.

Credentials, access tokens, private keys, secrets, production configuration and
unsanitised local or production logs are also prohibited.

## Permitted fixtures

Canonical fixtures must be synthetic or generated independently of patient
data. A durable regression derived from local diagnosis must be reconstructed
as an independent synthetic case; patient data must never become a fixture,
golden or evidence artefact.

## Local patient-derived testing

Patient-derived data may be used only outside every repository after an
automated, reviewable DICOM PS3.15 de-identification audit has passed. Passing
that audit permits local test use only and does not permit commitment,
publication, packaging or evidence inclusion. Full audit records, commands,
paths, logs, mappings, content digests and test outcomes remain local.

Only a separately authorised, non-identifying administrative manifest may be
recorded, and it must contain no patient-derived value, exact local path,
content identity or linkable dataset identity.

## Incident response

If prohibited material is discovered, stop distribution and report it through
the private process in [`SECURITY.md`](SECURITY.md). Do not copy the material
into another issue, branch, patch, archive or diagnostic report.
