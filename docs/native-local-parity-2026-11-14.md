# Native local parity qualification, 2026-11-14

The separate macOS **Cave Restaurants QA** app passed **48 test cases plus suite teardown** in 6 minutes 39 seconds. This was not the product entrypoint, a deployment, or feature activation.

- Product source: `892914ca25fde4211942b2764e0ea8a38f22385c`, plus the expanded `integration_test/ingredient_cashier_native_test.dart` entrypoint committed with this note.
- Full QA bundle SHA-256: `57d5bd3845b34ce29b3a3d8f27ebeffa27037ec11010a142c46d2726d835a313`.
- Coverage: 9 cash/tender, 7 table/split, 10 cashier lifecycle/display, 2 receipt-dialog, 4 fake print-policy and 16 SQLite coordinator/loyalty/receipt cases.
- Native network creation and printing channel were denied; printer-policy cases used a fake platform. All data was disposable local fixture data. No real customer/payment/printer/provider was used.
- Build identity was temporarily QA-specific and normal product configuration restored. The guard verified exact executable and QA bundle; the owned process was stopped after completion, with exact PID absence subsequently verified.
- Startup emitted a desktop-multi-window invalid-engine/failed-send warning; SQLite factory notices also appeared. The complete suite nevertheless passed. This is not warning-free startup certification.

Retained evidence on the execution Mac:
- `/tmp/restaurants-native-local-parity-build-20261114.log`
- `/tmp/restaurants-native-local-parity-run-20261114.log`
- `/tmp/restaurants-native-local-parity-evidence-20261114.json` (full bundle manifest and entrypoint diff)

The final counter `+49 All tests passed!` includes teardown: it is not 49 business cases. Independent review confirmed source identity and suite result.

**Scope limit:** mixed-stock backend changes were developed after this artifact was built. This result does not qualify those later changes, general mixed-cart UI, noncash provider recovery, physical printer behavior or production activation. Automatic ingredient checkout remains OFF.
