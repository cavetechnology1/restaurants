# Ingredient cancellation, discard and credit acceptance

Automatic ingredient checkout remains OFF. These are fake local data tests and conservative design boundaries, not permission to refund money or restock food.

## Separate physical stock from financial credit

| Situation | Existing safe behavior / required operator action |
|---|---|
| Unprepared, unpaid table canceled | No completed sale means no automatic ingredient consumption. Closing the local table does not create inventory movement. An active payment journal separately requires explicit cash review; cancellation alone is not proof of no cash. |
| Prepared and discarded before any completed sale | Closing the table alone does not account for consumed ingredients. Record one explicit audited waste movement for the actual quantity. Reuse the same event key on retries. Never reverse waste just because a financial cancellation occurred. |
| Prepared meal already recorded as a sale, then credited | Original recipe consumption remains. Financial credit does not restore ingredients and must not automatically deduct waste a second time. Preparation/discard classification is currently a manual operational note, not a second physical stock movement. |
| Paid but genuinely unprepared cancellation | Conservative current behavior retains the sale's ingredient debit. There is no durable preparation-state or linked quantity-capped release workflow. Any future release needs explicit reviewed evidence and an audited adjustment tied to original consumption, not the current recipe. Do not infer this from refund alone. |
| Partial credit, repeated callback or restart | Original consumption stays immutable. Credit operation key/fingerprint prevents duplicate financial records; returned quantity is capped. A distinct physical adjustment is not automatically produced. |

The existing return service records **local credit notes**, not payment-provider refunds. Ingredient-qualified sales have original `stock_applied=0`, so `restock:true` is rejected even if current finished-product stock tracking is later switched ON. No-restock credits emit zero-delta finished-stock movements and do not touch ingredient consumption or balances.

The manual ingredient ledger preserves quantity, reason, source reference, event key and timestamp; it does not yet store a structured operator identity or refund/preparation-disposition link. UI role checks are not a substitute for that attribution in a future disposition workflow.

Manual waste records are idempotent for the same exact key/payload, and waste reversal is rejected. Different keys are distinct manual events: the current ledger does not deduplicate semantically similar operator entries or link them to a capped refund disposition. Do not claim otherwise. This missing operational linkage is an activation consideration, not a reason to add guessed restocking policy.

## Acceptance evidence

Verification: **47 focused tests passed** (ingredient integration/manual ledger and local/linked return suites). Analyzer has no errors or warnings, only four inherited style infos. Fake SQLite tests cover:
- Unprepared unpaid table cancellation: no sale, no new ledger movement, unchanged raw and finished stock.
- Prepared unsold discard: explicit -50g waste, concurrent identical retries and reopen create only one debit; reversing waste rejects.
- Completed ingredient sale: two partial no-restock credits total the full quantity; concurrent replay and reopen do not duplicate credits or restore ingredients.
- Changed replay reason, over-return and finished-stock restock reject; original stock policy still protects after a current setting change.
- Sale replay after credits still uses the original sale/consumption snapshot and never deducts again.

## Native QA prerequisites (no build started)

1. Sufficient measured free space for the **incremental** macOS QA build, build cache and isolated fixture while retaining at least 2 GiB free throughout. Current roughly 3 GiB free is not a safe justification to start a heavy build. Do not delete unrelated files to make space without the separate authorized cleanup workflow.
2. A separate qualification executable/entry point with automatic consumption enabled only for QA. Its application support, preferences and SQLite paths must be provably isolated from the real app, with a marked disposable fake fixture. The shipping gate and shipping artifact stay OFF. No real account, cloud/provider credentials, printers or production services.
3. Available Mac GUI session and permission to operate that QA application. Record exact source SHA, executable identity, fixture directory ownership and process ID before any termination; never kill unrelated apps.
4. Fake cash-only scripted cases: full/split sale; unpaid cancel; prepared discard manual waste; partial/full local credits; uncertain cash review; original actor versus changed actor; route navigation; restart at begun/recorded/committed/acknowledged/reviewed boundaries. Verify the same immutable key, exact ingredient balance, one logical sale/tender, explicit receipt review and authoritative table remainder.
5. Independent review of native evidence and unresolved disposition policy before enabling. Existing widget tests, fresh SQLite/provider reopen and owned test-worker SIGKILL tests do not substitute for packaged native application evidence. Offline card acceptance and physically ambiguous printer output remain separate and unqualified.

### Source-ready native cashier entrypoint

`integration_test/ingredient_cashier_native_test.dart` groups the existing tender, split and screen lifecycle suites under the native integration-test binding. It deliberately refuses to run without the explicit `CAVE_NATIVE_INGREDIENT_QA=true` compile flag, macOS, and `CAVE_NATIVE_QA_EXECUTABLE` matching the exact canonical executable inside a separately named `*QA.app`. It does not call the normal product `main`, which starts background services.

The initial and between-test path provider denies application-support access; each existing fixture must first install its own disposable temporary path before initializing SQLite. Dart `HttpClient` creation is denied, and the printing method channel is intercepted with zero calls asserted. These guards are not a system firewall: raw sockets/native-plugin networking and platform preferences still require review of the actual QA package and separate bundle identity before native execution.

This entrypoint is source-ready and statically analyzed only. Reused host widget tests are not native execution evidence. A standard runner that builds the normal product bundle will intentionally fail the separate-QA executable check. The future build/launch must preserve the explicit environment and identify the distinct artifact; do not relax the guard to make the regular product executable pass.

Space checkpoint: Restaurants had only ~154 MiB of test build output and no macOS build/Pods, with ~3.2 GiB free. A comparable current POS macOS build occupied ~1.29 GiB, already more than the ~1.2 GiB headroom above the mandatory 2 GiB reserve. At least 4 GiB free is a planning floor, not a guaranteed peak estimate; coordinate other builds and monitor growth. Inactive Restaurants test caches (~154 MiB) are regenerable but not enough by themselves. No cleanup or native build was performed for this step.
