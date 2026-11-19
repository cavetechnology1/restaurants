# Retained Restaurants protocol source qualification — 2026-11-19

The **136 original named blocked cases now execute and pass** through the
retained implementation with explicitly injected synthetic transports. This
resolves that scoped source-test blocker. The normal application still has no
legacy Shops authority or network dispatch. This is not a whole-suite, native
artifact, live integration or release claim.

The [historical failure inventory](legacy-baseline-failure-applicability-20261118.json)
and its observed failure counts remain unchanged. Current evidence belongs in
[this separate record](legacy-protocol-qualification-20261119.json).

## Actual extraction

- The original implementation moved once to `legacy_shops_protocol.dart` with
  its eleven parts. Its constructor requires immutable authority and transport
  ports. `StoredLegacyShopsAuthority` invokes the retained credential revision,
  Accounts lease/admission and profile-binding algorithms. Central/profile reads
  also require explicitly supplied Accounts/canonical clients; no hidden default
  reader is admitted. No constant token callback replaces those checks.
- The normal `CloudSyncService` compatibility facade hardwires final closed
  ports. Its old per-instance flags select no authority. The literal false product
  boundary remains; overriding a public online hint cannot enable inherited
  token, HTTP, profile or clock operations. Existing local/UI fake subclasses
  remain compatible. Retained actor/shop values remain local provenance only.
- HTTP, image download, routing and clock policies are explicit transport inputs.
  `LegacyShopsRoute` is an unmounted, required-input instance adapter. The normal
  `ApiRoute` behavior/map/probes remain byte-for-byte equivalent after its one new
  type export. No global mapping or production route was enabled.
- Four operational services accept the narrow `CloudOperationalPort`; their normal
  providers still supply the closed facade. Static utilities/activity/settings
  state forward to one implementation, preserving the shared full-sync lock.
- The exact `_ackCatalogSnapshot` SQLite transaction moved unchanged to
  `catalog_snapshot_acknowledger.dart`, with existing callers delegating to it.
  Five direct SQLite cases prove exact ACK, concurrent edit preservation,
  cloud-ID-only mapping exemption, missing-row behavior and rollback on failure.

## Preserved cases and fixture repairs

All twelve original test families retain their test title expressions, business
expectations and skip configuration. They now instantiate the explicit isolated
fixture backed by the actual SecretStore/Accounts algorithms. The fixture seeds
the real `restaurants_` native secret namespace. It does not override token
admission, enable the facade, or remove financial receipt/actor/revision checks.

The three blocked routing cases previously contained sanitized/malformed URL
literals and demanded a removed global mapping. Their instance fixture now uses
synthetic Google/proxy endpoints and explicit service mappings, retaining the
routing/selection/persistence assertions and proving the original path/query is
preserved. The production map remains empty. No existing test was skipped or
archived. Executing the previously blocked algorithms exposed no additional
business defect requiring an algorithm change in this cohort.

## Verification

`tool/verify_legacy_protocol_extraction.py` compares the exact historical baseline
against 165 retained main method bodies, all eleven parts, the exact extracted ACK
transaction and 705 expectations across all twelve families. It also checks the
136-case roster, unchanged title expressions/skip configuration, the literal false
boundary, original normal routing behavior, direct imports and enabled-adapter
construction. Its normalizations are explicitly limited to class/library
relocation, named method-specific port/guard plumbing, formatter trivia and the
four reviewed routing fixture literals. It neither chooses nor skips tests.

Run the proof independently:

```sh
python3 tool/verify_legacy_protocol_extraction.py --report /tmp/restaurants-legacy-proof.json
```

The final focused cohort passed **174/174, no skips**, including all twelve
families, the five ACK cases, six normal-boundary cases and the new default
first-run/catalog/setup regressions. The boundary cases exercise actual positive
HTTP/profile/Accounts canaries before requiring zero dispatch and row-for-row
local preservation, including a fake online-hint subclass and omitted explicit
profile/Accounts adapters. All original financial/idempotency assertions remain.

The two earlier brace-style infos in
`test/support/ingredient_cashier_restart_worker.dart` were subsequently corrected
without changing worker behavior. The original analyzer log hashes and precise
claim limits remain unchanged in the current JSON record; the final combined
source analyzer subsequently reports no issues; whole-product results are
recorded separately. The combined
whole-product suite and actual source/artifact acceptance remain coordinator
gates. No app artifact, customer data, live provider or deployment
was changed by this extraction.
