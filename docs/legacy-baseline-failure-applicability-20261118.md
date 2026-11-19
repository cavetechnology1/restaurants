# Retained baseline failures: applicability, not resolution

> Historical evidence is retained below. The 136 named cases now execute and
> pass in the separate [2026-11-19 retained-protocol qualification](legacy-protocol-qualification-20261119.md).
> Normal legacy runtime remains disabled; this does not rewrite the historical run.

Read-only diagnosis of the retained 2026-11-18 aggregate at `2f16bac`:
**2,137 passed, one existing skip, 136 failed**. The exact 136 names, first
failure evidence, stack locations, source-gate applicability and retained-log
SHA-256 are recorded in
[`legacy-baseline-failure-applicability-20261118.json`](legacy-baseline-failure-applicability-20261118.json).

All original cases and business assertions remain present, active and unresolved.
This is not an exclusion list or a skipping runner. A focused green boundary test
does not establish archived protocol acceptance or make the full suite green.

## Current product behavior

`PosProductBoundary.legacyShopsEnabled` is a literal false. The Restaurants
facade does not perform legacy Shops cloud authentication, sync, discovery,
canonical-profile reads, till PATCHes or proxy probes. Retained local shop IDs
remain visible for provenance; they are not permission to send. Core local
operation must remain free, offline and independent of Cave authentication.

Most failures stop at a null token or an earlier fixed-off facade check. The
billing suite has an additional earlier stale fixture: it seeds
`cloud_sync_id_token` while the production secret backend reads
`restaurants_cloud_sync_id_token`. Its observed error is `Please sign in first.`
before capability checks. Correcting that fixture would still encounter the
fixed-off token boundary, based on source tracing; no corrected archived run was
performed or claimed.

Two failures are 30-second test timeouts awaiting mocked HTTP callbacks that
cannot dispatch: cloud-sync overlap waits for a products query, and two-till
revision fencing waits for two create callbacks. They are not evidence of a
reachable native/offline deadlock.

## New boundary regression and its limits

The added case in `test/standalone_boundary_test.dart` uses synthetic records
and the correct secret namespace. It proves the retained actor is recognized,
then invokes real purchase/product/order/due upload, discovery, heartbeat,
profile, sign-in, proxy-check and scheduler entry points in both per-instance
Accounts modes. Every local user table is compared row-for-row before/after.

Positive canaries first exercise the actual package:http zone interceptor,
the canonical reader's client factory/request path, and each injected Accounts
method counter. Only after those canaries are verified are their observations
cleared and zero-dispatch assertions evaluated. Accounts counters observe the
injected restore/renew/admission/sign-in methods only. They do not qualify a real
system-browser flow, the native Accounts transport, or independent Cloud runtime.
No test launches a production app or performs a live request.

This coverage is intentionally different from, and cannot replace, the 136
blocked legacy protocol cases. In particular, lack of dispatch cannot prove a
server receipt, financial replay, canonical acknowledgement, lost-response
recovery, remote deletion or two-till settlement protocol.

## Smallest meaningful extraction proposal

The existing `_ackCatalogSnapshot` transaction at
`lib/core/services/cloud_sync_orders_reconciliation.dart:523–542` can be
extracted unchanged into a transport-free SQLite helper, with the retained
production call sites delegating to it. Direct SQLite tests can verify the
unchanged-row ACK, concurrent edit preservation, cloud-ID-only mapping exemption,
missing-row behavior and transaction failure. It is a useful production-code
subcontract, not a duplicate fake protocol or a boundary override.

That extraction is only proposed here. Even after successful direct tests,
all original full-transport assertions must remain until equivalent executable
replacement coverage exists. The direct helper does not independently make the
archived suites qualified. No extraction, runtime opt-in, source change, native
activation, entitlement/catalog change or release acceptance is claimed.

## Focused verification

`flutter test --no-pub test/standalone_boundary_test.dart` wrote complete
**four tests passed** output, including the new boundary case, to the retained
`restaurants-standalone-boundary-20261118.log`. The post-test shell wrapper
subsequently failed because `status` is reserved in zsh, so this is a verified
passing Flutter output, not a successful wrapper exit claim. Analyzer and the
final aggregate remain coordinator verification gates. The 136-case retained
baseline remains unresolved.

## Reproducing the inventory check

The JSON is a diagnostic snapshot, not test-run configuration. A reader can verify
that `failures` has 136 unique `(suite, test_name)` pairs and that its suite
counts sum to 136. The retained log is external diagnostic evidence; its SHA-256
identifies the exact input without committing logs or credentials.
