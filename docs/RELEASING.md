# Cave Restaurants beta readiness

This guide replaces inherited POS deployment instructions. A source commit, a
Flutter build, or a focused synthetic pass is not a released Restaurants app.
The owner may authorize a beta for testing; full production release is separate.

## Product and offline boundary

- Product: Cave Restaurants; macOS bundle ID `technology.cave.restaurants`.
- Local database: `cave_restaurants.db`. Never adopt or overwrite a POS database.
- Offline owner/staff setup and local restaurant operations do not require a Cave
  account, Cave Cloud subscription or Cave Shop.
- Cave Accounts is the only identity authority for optional online features.
  Cloud owns commercial records; Restaurants owns its operational data.
- Legacy Shops networking stays disabled. Never enable it to satisfy inherited
  tests or obtain a release artifact.

The repository has no reviewed Windows installer or general customer publishing
script. Do not run old POS commands, reuse POS installers, or infer Hosting targets
from historical documentation. Verify the actual beta destination and preserve
existing landing assets and downloads before any separately authorized upload.

## Backup destination isolation

Restaurants publishes new ZIPs and SQLite snapshots under
`cave-restaurants-backups-v1/manual` and `cave-restaurants-backups-v1/auto`
inside the selected destination. Each completed output has its own filename.
Retention consults a local publication ledger outside restored business data:
only unchanged files this installation published in that namespace can be
retired. Archives pinned by order history are exempt. A clock rollback suspends
date-based pruning. Keep the original file for recovery if ownership is unknown.

Both pre-restore undo snapshots exempt the selected source file from retention,
including when opened through a link. Copy an input outside the active data
folders first if restoring it would replace its own location. An interrupted,
unregistered empty publication reservation is preserved but not shown as a backup.

Older flat ZIPs and `auto/*.db` are still listed. Their names never authorize
overwriting, pruning, or restoring them: restore requires an embedded Restaurants
identity, while old unmarked files can be browsed read-only. A shared folder
is not a cross-product migration. The product marker and local checksum guard
against accidental mix-ups, not a malicious filesystem administrator.

## Source qualification

Use the pinned dependency lock and a supported Flutter toolchain. With dependencies
already cached:

```sh
flutter pub get --offline
flutter analyze
flutter test --no-pub
node --test server/saas/test/*.test.cjs
dart tool/cloud_commercial_contract_test.dart
```

Record exact source revision, commands, passes, skips and failures. Existing
inherited legacy Shops tests currently include expectations incompatible with the
permanent standalone boundary. Keep their failures visible until they have been
properly reconciled; do not claim a clean full suite from selected test runs.
Emulator-dependent skips are not emulator acceptance.

`test/offline_first_sale_journey_test.dart` exercises no-account setup, an owned
synthetic SQLite sale, stock movements and repeated database reopen while rejecting
Dart HTTP. It is not a native process restart, hardware power cut or installer test.

## Native beta qualification

Compile a fresh candidate only from the reviewed revision:

```sh
flutter build macos --release --no-pub --target=lib/main.dart
```

This builds locally. It does not stage, install, upload or deploy. Preserve the
2 GiB free-space reserve used by existing native qualification workflows.

Before offering the resulting artifact for testing, qualify the actual normal
entrypoint and packaged artifact against isolated synthetic data:

1. Check bundle identity/version, signature integrity, supported architectures,
   entitlements and database/keychain isolation. Do not install over another
   product or access customer records.
2. First launch, local owner setup and cash sale without online authentication;
   quit/relaunch and confirm exactly one sale and the expected stock effects.
3. Table edit/save/cancel, waiter permissions, split remainders, preparation state,
   ingredient units/rounding, payment failure/uncertainty and receipt recovery.
4. Crash/relaunch and backup/restore, including historical bills and recovery
   journals. Do not infer power-cut safety from an in-process database reopen.
5. Same-PC kitchen window, explicit printer selection and no automatic retry of
   an uncertain printer attempt. Real printer/driver/touchscreen acceptance remains
   separate from fake or screen-only tests.
6. English/Arabic, RTL, large text, supported display sizes, dialogs, interrupted
   navigation and permission boundaries.

Keep automatic ingredient and provider gates at their reviewed defaults unless
the exact candidate has separately qualified the enabled workflow. Do not silently
enable paid rights or turn a manual payment record into provider-confirmed money.

The existing `integration_test/` and `tool/qualify_*` harnesses are isolated QA
surfaces. Their evidence has value but does not alone qualify a normal customer
installer. Never distribute QA binaries as the product.

## Optional Cave Cloud pilot

See [native Cloud qualification](native-cloud-qualification.md). The current
`CAVE_NATIVE_CLOUD_SETUP_ENABLED` path is default-off and deliberately unavailable
in release binaries. Source transport tests do not qualify actual native client
registration, server routing, Accounts consent or revocation.

Do not remove that guard simply to package a beta. First qualify the separately
authorized native pilot with actual registered clients and test-only organizations.
Pending or canceled plan requests do not create payments or paid access. Provider
settlement, signed offline license issuance and paid-feature enforcement need their
own complete acceptance before subscriptions can be advertised as working.

## Artifact review and publication

Record a checksum for the final immutable package and the exact tested source.
Preserve prior artifacts; do not overwrite a published package with new bytes at
the same URL. Verify the downloaded bytes after any authorized beta publication.

No Apple distribution signing/notarization or Windows signing is established by
this guide. Gatekeeper/SmartScreen may block an unsigned beta; disclose the actual
status and test the supported installation path rather than promise a bypass.
Resolve bundled font/third-party distribution rights before public distribution.

A download landing or uploaded binary is not proof of paid enrollment, payment,
Cloud integration, printer compatibility or production readiness. State the
verified beta scope and remaining limits alongside the artifact.
