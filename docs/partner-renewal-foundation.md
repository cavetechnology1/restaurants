# Partner renewal foundation

Implemented in an isolated future-feature branch. **Not connected to live UI,
backend redemption, payments, license cache or paid feature enforcement.** This
is not an end-to-end partner program and cannot activate a customer's software.

## Client/domain contract

`PartnerRenewalRequest` carries a monthly/yearly request, redemption code,
partner, customer/system reference, installation and referral identifiers. It generates
an immutable UUID request ID. Retrying the same request keeps that ID. A code is
never interpreted as a local date/feature unlock; its text is excluded from
`toString`. Do not log or persist `toJson()` (it contains the redeemable code).

`PartnerRenewalTransport` is an intentionally unimplemented online boundary.
`PartnerRenewalClient` verifies its returned signed token against a provisioned
trusted public key and trusted clock health. The signed claim scope must exactly
match all request identities, period and request ID. Expired/future-issued,
malformed, wrong-purpose, tampered or differently scoped responses are rejected.
The signing schema in this foundation is a proposed contract, not a claim that
an existing endpoint emits it.

A verified `PartnerRenewalGrant` is NOT a `LicensePayload`. It cannot be passed
to the existing paid-license gate. No old paid token is overwritten on network
failure or rejection. Existing free sales/catalog/history and paid expiry/grace
semantics remain unchanged. The backend, not the client, decides calendar-month
renewal, anniversary/year boundaries, stacking and authorized dates.

## Required before enabling redemption

- Implement an approved authenticated HTTPS service. Derive partner eligibility
  from verified identity/roles, never these caller-provided IDs. Authorize the
  customer/system reference, installation and referral association against trusted
  records. The partner must authenticate with an eligible partner account. The
  customer does not need a Cave Account: `customerReference` is a partner-scoped
  customer/system reference, not login proof or a cloud account identifier.
- Consume codes atomically; enforce expiry/revocation, exact scope and use count.
  Bind the idempotency key to the full request: repeated identical request returns
  its original result; different content with the same ID is rejected. Handle
  concurrent redemption and lost responses, with rate limits and audit events.
- Provision/pin the public verification key in trusted app configuration; never
  accept a key from a code, response, user form or arbitrary caller. Keep signing
  private keys server-side. Define rotation/revocation and trusted time refresh.
- Approve partner/installation enrollment, replacement-device and transfer rules.
  Persist pending request identity securely if retry must survive app restart;
  this first domain layer only retains retry identity within the request object.
- Add a durable verified-grant store and explicit entitlement adapter preserving
  existing signed paid checks. Decide paid module boundaries/prices separately.
  Do not repurpose this grant as the current shop subscription token.
- Add owner UI with status/errors, tests against a nonproduction real backend,
  and offline/expiry/retry/upgrade/backup verification. Expired optional paid
  features must never disable free checkout, reading history or exporting data.

No signing secrets, prices, paid gates, network endpoints or production changes
are included here. Unit tests use generated ephemeral test keys and fake transport.
