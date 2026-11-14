# Manager controls and manual Whish qualification

Date: 2026-11-14. Source baseline `de143a3` plus the reviewed changes in this checkpoint. Automatic ingredient consumption remains **OFF**. This is not deployment or general release approval.

## Implemented behavior

- Owner/manager checkout controls show persisted request separately from build availability. An unavailable build cannot save ON. Unresolved requests prevent changes; recovery remains discoverable while OFF. A shared checkout lease prevents mode changes during an ordinary checkout and prevents checkout starting during a preference write. Successful writes refresh the shared cache even if the original screen or actor changes.
- Manual Whish uses its own immutable payment-method journal, preserves the existing full-total-only economics and requires exact bounded base-currency observations without change. Invalid partial, excess, sub-precision, foreign-tender and changed-method declarations do not attach settlement or change orders/stock. This records a transfer observed outside the app; it never calls a provider or requests another transfer during recovery.
- Fresh checkout freezes the selected method before asynchronous recovery checks. Whish settings are verified before creating intent and the same settings object is used for the in-flight display/dialog. Transient loading or unavailable settings no longer silently switches Whish to cash. Unavailable settings require an explicit retry or alternative choice before payment starts.

## Failures found and corrected

The first packaged run passed 52 business cases and failed six Whish UI cases. The focused diagnostic rerun preserved those failures. It established a real cashier race: the dropdown selected Whish but the durable intent contained cash after the settings subscription disappeared during recovery UI and reloaded. Removing the build-time fallback and freezing the selection corrected this.

A separate fixture problem left a rejected amount of 1 in the native field after synthetic input requested 2. Integration binding normally leaves the real platform text-input client active. The packaged fixture now registers the SDK TestTextInput channel only when absent and restores it after the test. It never assigns controllers directly. These are synthetic-input native UI tests, not real keyboard/IME or payment hardware certification. All rejection, persistence and stock assertions remain; diagnostics fail rather than suppress errors.

Independent review also caught a saved-preference cache race after navigation/session change; both reproduced failures now pass. Arabic 360px/2x layout coverage scrolls to visible controls rather than silently missing offscreen taps.

## Verified results on the final source

- **274 affected host fake-data tests passed** in 1m13s on final code, including cash/tables, stock, loyalty, return/disposition and printing-policy regressions. Retained log: `/tmp/restaurants-manager-whish-final-host.log`.
- Focused Whish UI: **8 cases passed** (1m39s), including actual fresh confirmation, cancellation/recovery, mode OFF, partial table checkout, genuine no-value settings loading after inactive/resumed, and unavailable settings with no journal/order.
- Final bounded manager/noncash UI and backend suite: **60 business cases passed** (4m42s). The logged +61 includes teardown. This is a clean final run, distinct from preserved earlier failures. Its 60 cases are manager controls (13), noncash journal (13), noncash UI (23), mode discovery (3), mode permissions (4), and recovery bridge (4); it does not rerun the separate fresh-cash native suite.
- Packaged Whish backend SIGKILL/relaunch: **3 boundaries passed**, begun/unknown, recorded/precommit, and committed receipt awaiting review. Original method/key/full amount remain bound; explicit no-payment leaves zero orders, while settlement creates one sale/stock movement with replay safety.
- Packaged actual cash-cashier UI with mode OFF: **3 boundaries passed**, unpaid/unknown, recorded, and receipt. New checkout stays disabled while the original request remains recoverable.
- Nine native-runner guard tests passed. Independent review verified all six lifecycle marker sets, tokens, original keys, amounts, balances, source fingerprints and bundle identities.

The Whish restart cases are backend lifecycle cases, not Whish UI-specific process-crash acceptance. The cash OFF cases are actual cashier UI lifecycle cases. Do not conflate these categories.

## Isolation and retained evidence

No product main/startup, customer data, real provider, charge, refund or physical printer was used. QA uses a distinct app/container, denies ordinary application data paths, HTTP and native printing, checks exact executable/PID/source/bundle identity, and enforces a 2.5 GiB build reserve plus a 2 GiB minimum before lifecycle launches. Only owned QA processes are stopped. All owned processes are absent and normal AppInfo/Podfile.lock were restored. Existing multi-window/SQLite and plugin build warnings remain; this is not warning-free product startup certification.

All three final artifacts used identical full source snapshots:
- Focused widget bundle: `bee6b3ffcd8ef74621b7b1bbe92b7d268c37aeb2e780bd570b88d029f868eda9`.
- Bounded manager/noncash widget bundle: `99d682d508d89361f9ee8db72f286e32e318c4beb6019daeece47bf12576efb0`.
- Lifecycle bundle: `24b7df8d5a710950ecc1c249e4de977b74f4ccb191403509d88775db6fa986e3`.

Execution-Mac logs/manifests are retained under these prefixes:
- `/tmp/restaurants-native-manager-whish-20261114-*` (initial failed run).
- `/tmp/restaurants-native-whish-diagnostic-20261114-*` (diagnostic failures).
- `/tmp/restaurants-native-whish-racefix-20261114-*` (focused final pass).
- `/tmp/restaurants-native-manager-whish-final-20261114-*` (full final pass).
- `/tmp/restaurants-native-manager-whish-lifecycle-20261114-*` (six lifecycle passes and per-fixture paths).

## Remaining activation boundaries

The capability remains false. Original offered currency/rates and Whish recipient context are not yet durably snapshotted before tender; unknown-payment recovery currently accepts original base-currency declarations only. Freeze the original rate set and observed tender rows, preserve conversion mathematics and old payload hashes, then qualify foreign/mixed-currency and split/restart recovery before availability. Do not silently remove existing currency choices or use changed rates to reinterpret a pending payment. In-flight Whish settings freezing is not a durable recipient/QR-bytes snapshot.

Returns do not imply ingredient restocking. Local kitchen ticket delivery, same-PC chef window and safe printer dispatch are separate requested work; this checkpoint does not certify those paths or physical printer output.
