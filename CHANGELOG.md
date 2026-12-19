# Changelog

## Unreleased

- Keep known HTTP errors when compressed response data is damaged. Reject malformed Unicode and conflicting retry fields before repeating submissions.

## 0.1.0

- Added 14 public operations for registration checks, tax rates, queued validation and webhook management.
- Added immutable Ruby records, RBS signatures, keyword options, typed errors, cancellation and safe retries.
- Added offline VAT, GST and EORI checks, block-based mocks, signed event verification and checkout examples.
- Added clean gem verification for plain Ruby and Rails consumers.
- Hardened batch accounting, provenance checks, webhook evidence and cancellation during decoding.
- Suppressed unsafe retries after incomplete error bodies or ambiguous delay headers and aligned local and remote handling of pasted identifiers.
- Rejected duplicate JSON members in responses and signed webhook bodies across bundled Ruby JSON versions.
