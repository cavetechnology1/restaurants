# Fresh checkout and activation-independent recovery qualification

Date: 2026-11-14. Product source is `122c7a98b6a2a1e292ca4e54f362777e630c14a5`; this increment changes QA sources only. Both native artifacts recorded identical full tracked/untracked source snapshots. Automatic ingredient consumption remains OFF.

## Verified results

- **250 combined host fake-data tests passed**. The expanded noncash UI file has 15 passing cases. Four new cases use actual customer, method, recipe, confirmation and split-bill UI rather than pre-seeding the payment journal: partial card, unpaid due, and each method through a fresh partial-table sale. They verify a durable unknown intent before confirmation, recorded amount/tenders/receivable, recipe and finished stock, authoritative table remainder/sent counts, and explicit receipt review.
- **36 packaged widget cases passed**, plus teardown, in 2 minutes 17 seconds. `+37` includes teardown. Coverage includes the fresh flows above, original recovery cases, OFF-mode and malformed-setting recovery, operator changes, persisted-mode permissions and recovery-only authority.
- **6 packaged noncash backend SIGKILL/relaunch boundaries passed**: card and due, each at begun/unknown, recorded/precommit, and committed receipt awaiting review. Card records an observed partial amount; due records no tender. Each relaunch verifies the frozen original request, unchanged unknown state or exactly one sale/consumption, correct receivable and explicit terminal review. These are backend lifecycle cases, not fresh card/due UI crash cases.
- **3 packaged actual cash-cashier UI SIGKILL/relaunch boundaries passed with recovery OFF**: unknown, recorded and receipt states. Seed uses the qualification override; the separate verifying app process mounts the actual cashier with new managed checkout disabled and the real recovery-only adapter. Evidence asserts `recoveryModeOff=true` and `newSaleEnabled=false`, original request and stock/receipt invariants.
- Analysis of the three changed Dart QA files found no issues; eight Python runner guard tests passed. Independent review approved the source and evidence. Results above are separate categories, not a claim that native noncash UI crash boundaries were exercised.

## Isolation and identity

The two QA builds ran sequentially, using the separately identified **Cave Restaurants QA** app and dedicated QA sandbox fixtures. Product main/startup was not launched. The harness denies HTTP creation and the native printing channel, and denies normal application data paths before disposable fixtures are installed. No customer records, live payment provider, charge, refund or physical printer was used.

Build scripts enforced a 2.5 GiB reserve and 900-second build deadline, restored normal app identity and Podfile.lock, and recorded full source and bundle manifests. Lifecycle markers require the exact token, source fingerprint, executable and owned PID. Only the launched seed PID is killed; verify processes are stopped in bounded cleanup. All 19 owned QA PIDs were subsequently confirmed absent. Startup emitted existing desktop multi-window and SQLite-factory warnings; this is not warning-free product startup certification.

- Widget bundle SHA-256: `8dad05a9c8057dd5b061070ab8f4414c358f4dc1a75f8971eb9caa9696eadf83`.
- Lifecycle bundle SHA-256: `356397bab1f3bb66595a5968776b6898e57c6a0422fdab60770f947e4ef177a8`.
- Lifecycle guard source fingerprint: `d82d99b14f8052c115a396d37fcaabda6be605900ea1d2d0e8cf83f8075461f0` (scope listed in each runner manifest; full source snapshots are also retained separately).

Retained execution-Mac evidence:
- `/tmp/restaurants-fresh-final-combined.log`
- `/tmp/restaurants-native-recovery-20261114-{build,run}.log`
- `/tmp/restaurants-native-recovery-20261114-evidence.json`
- `/tmp/restaurants-native-lifecycle-20261114-{build,noncash,cashier-off}.log`
- `/tmp/restaurants-native-lifecycle-20261114-evidence.json`
- Each lifecycle log lists dedicated QA sandbox fixtures retaining ready/done/verified markers, runner manifests and process logs. They are not deleted by the runner.

## Remaining release boundaries

This qualifies the stated fake-data flows; it does not activate automatic ingredients or deploy a product. Production activation controls and their final acceptance remain to be finished. Managed Whish, actual payment processing and real hardware are excluded; manual card confirmation only records an externally observed amount. No refund infers ingredient restocking. Fresh noncash UI-specific process-crash coverage must not be inferred from the separate backend and cash-UI lifecycle tests. Other table/waiter/kitchen release polish is not certified by this checkpoint.
