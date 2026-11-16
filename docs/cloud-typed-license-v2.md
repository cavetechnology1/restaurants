# Typed Cloud license v2: source only

No production key, issuer, lease duration, device proof, trusted persistent state,
settlement authority or runtime activation is provided. The adapter is optional
constructor injection only; ordinary product behavior remains on its existing path.
Zero grace is the default; max lease is mandatory trusted configuration.

Envelope: exact algorithm Ed25519, keyId, payload, signature. Domain is
CaveCloudOfflineLicense/v2 followed by NUL, pinned keyId, NUL, encoded payload.
Schema2 signs issuer, organization, product, instance, device, revision, issuedAt,
expiresAt, offlineUntil, features and limits. Limits are finite typed quantities
(kind finite, value nonnegative safe integer). Zero means zero, never unlimited.
V1 and legacy Shops RSA tokens are not converted. Unknown capabilities deny.

Trusted configuration supplies a pinned32-byte public key and expected bindings;
no key URLs or payload-selected trust. Device text is binding, not possession.
State scope includes issuer/org/product/instance/device, not subscription/keyId.
A trusted store must explicitly provision initial state; missing/corrupt/unavailable
state never resets. Highest revision and exact encoded-payload digest reject
rollback and same-revision equivocation. Revoked is sticky. Every paid decision
requires atomic CAS before returning and a fresh clock/current-context check.
Late CAS after timeout may advance state but cannot grant that timed-out call;
unresolved operations retain capacity until settled. No reusable paid grant escapes.

ProductService, CustomerService and AuthService use a prepared creation check.
With no Cloud injection, existing legacy limits remain unchanged. With injection,
free products/customers/categories/brands and the first employee require no token,
state, account or network. Additional capacity is checked using the typed adapter,
not legacy null/zero/minus-one sentinel helpers. The existing legacy limit display
shows the free baseline in this optional lane; no paid status is fabricated.
Existing records are never removed when rights expire or are revoked. Trusted
state storage must be separate from the product SQLite transaction to avoid
reentrant database deadlock. No production store implementation is included.

Tests use ephemeral in-memory signing keys, synthetic CAS state and temporary
SQLite records, including the actual AuthService capacity path. They do not
qualify production signing, provider proof, key rotation, OS anti-rollback storage,
reinstall/restore, installer behavior, browser login or deployed end-to-end flows.

Every observed clock reading also advances an instance-sticky high-water, including
post-CAS expiry denial. This prevents rollback reuse within the instance. It is
not durable across process restart: a production trusted-clock/store protocol
must persist observations independently. No restart rollback resistance is claimed.
Cryptographic work also retains the outstanding slot until actual settlement.

Issuer serialization contract: emit ordinary compact JSON with unique member
names and safe integer numbers. The signature covers the exact encoded bytes;
the client never reserializes before signature verification. Dart JSON decoding
does not independently reject duplicate members in a correctly signed payload,
so issuer-side uniqueness remains a required implementation/qualification check.
The stored public-only Node ephemeral fixture verifies across Node and Dart;
it is not a production signer, authorization source or registered trust anchor.
