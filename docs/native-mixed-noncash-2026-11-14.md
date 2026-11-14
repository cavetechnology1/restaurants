# Mixed stock and manual card/due native qualification, 2026-11-14

This was the separate **Cave Restaurants QA** macOS app, not product startup, deployment or feature activation. Automatic ingredient checkout remains OFF.

## Results and source identity

- Full expanded run: **75 business cases passed, 3 failed**, plus suite teardown, in 7 minutes 31 seconds. All three failures were the same test selector ambiguity after cancelling a card review dialog: a fading dialog title and underlying button shared text. This was not a clean full-suite pass.
- Test-only correction: wait for the modal to disappear with a bounded deadline, then assert a unique enabled, hit-testable recovery button. Cancellation, no-payment, accounting and stock assertions were retained.
- Targeted native rerun: **12 card/due business cases plus teardown passed**, in 41 seconds. The final `+13` counter includes teardown.
- Comparing recorded tracked and untracked source hashes between artifacts found changes only in `integration_test/ingredient_cashier_native_test.dart` and `test/noncash_cashier_recovery_test.dart`. Product implementation was identical. The selected 78 business cases therefore have passing coverage across two runs, not a single clean full run.
- Base HEAD was `881c7c298dbc0e8bc73f6ad70f96372a78b0d396`, with the reviewed card/due changes committed with this note. Evidence manifests retain every included source-file hash and the working diff.
- Full QA bundle SHA-256: `42b44b2841e9b11e07cd035a12c0bb1ff57452d03097981c776353d015bdf20b`.
- Targeted QA bundle SHA-256: `26ce93de36368ec1becd83397dfcf25cc9e93d9d1afdd0bc059acd10881b8c71`.

Coverage includes mixed recipe/finished/untracked stock and immutable return provenance, manager product-source configuration, cash/table checkout and recovery, local loyalty, receipt/display and fake printing policy, card/due journal reopen and idempotency, partial/excess card accounting, later due collection without repeat stock movement, actual card/due recovery and partial-table remainder, plus invalid fresh-card input/cancellation. Card amounts represent operator-confirmed external observations; no provider charge is executed or retried.

## Safety and retained evidence

The exact separate QA executable and bundle identity were checked. Normal application-data paths were denied until each fixture installed its disposable local SQLite path. HTTP creation and the native printing channel were denied; print-policy tests used a fake platform. No customer records, live providers, real payments or physical printers were used. Build/run reserve was 2.5 GiB, with bounded build/test deadlines and owned-process-only cleanup. Normal bundle configuration and Podfile.lock were restored. Both owned QA process IDs were subsequently confirmed absent.

Evidence retained on the execution Mac:
- `/tmp/restaurants-native-noncash-20261114-build.log`
- `/tmp/restaurants-native-noncash-20261114-run.log`
- `/tmp/restaurants-native-noncash-20261114-evidence.json`
- `/tmp/restaurants-native-noncash-targeted-20261114-build.log`
- `/tmp/restaurants-native-noncash-targeted-20261114-run.log`
- `/tmp/restaurants-native-noncash-targeted-20261114-evidence.json`

SQLite factory notices and desktop multi-window startup warnings occurred. This is not warning-free startup certification. Independent review checked failure classification, correction, isolation guards and evidence.

## Remaining boundaries

Managed Whish remains unsupported; ordinary disabled checkout is unchanged. Production activation/recovery discovery when a mode is disabled is not delivered by this qualification. Successful fresh card/due and fresh noncash split selection are not fully qualified by recovery-focused UI cases. The card/due tests reopen SQLite but are not new packaged process-SIGKILL acceptance tests. Real device printing and provider behavior are not claimed. Refunds never infer ingredient restocking; explicit preparation/disposition review remains separate.
