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

## Guarded native QA build and run

A separately named macOS QA application can now be built and launched from `integration_test/ingredient_cashier_native_test.dart`. This is an isolated qualification artifact, not a product release or deployment. Automatic ingredient checkout remains OFF in the shipping product. The fixture-corrected native run passed **25 cases plus suite teardown** in 6 minutes 33 seconds using fake SQLite data and fake cash; see the evidence and remaining limits below.

### Prerequisites and boundaries

1. Measure available space against incremental build/cache/fixture growth and retain at least **2 GiB free throughout**. Coordinate concurrent builds. Do not delete unrelated files without the separate authorized cleanup workflow. Earlier ~3.2 GiB free and a comparable ~1.29 GiB POS build were insufficient headroom; a successful later build does not remove the ongoing reserve requirement.
2. Use the existing Homebrew toolchain on `PATH` for the macOS build prerequisites (`/opt/homebrew/bin:/opt/homebrew/opt/ruby/bin:/usr/bin:/bin:/usr/sbin:/sbin`); no toolchain installation was needed. Build the dedicated integration-test entrypoint with `CAVE_NATIVE_INGREDIENT_QA=true`, `INTEGRATION_TEST_SHOULD_REPORT_RESULTS_TO_NATIVE=false` for log-only results, temporary product name `Cave Restaurants QA` and bundle `technology.cave.restaurants.qa`, and restore the product configuration afterward. The normal product entrypoint and background services must not run. Do not install dependencies or change the shipping gate as an implicit workaround.
3. Set `CAVE_NATIVE_QA_EXECUTABLE` to the exact canonical executable inside that separate `*QA.app`. The entrypoint rejects a missing flag, non-macOS runtime, normal product bundle, symlink alias or mismatched executable. A standard runner retaining the product bundle name intentionally fails this guard; do not weaken it.
4. Use only disposable fake fixtures. The initial and between-test path provider denies application-support access until each fixture installs its isolated temporary path and SQLite factory. Dart `HttpClient` creation is denied; the printing method channel is intercepted and zero calls are asserted. These are not a system firewall: arbitrary raw sockets/native-plugin networking and platform preferences still need independent review. No real account, payment provider, printer, cloud credentials or production data is allowed.
5. Observe the scripted run through its log only. Do not query Accessibility or interact with the window mid-test: observation must not interfere with focus, modal cancellation or lifecycle behavior. Record source revision, QA artifact identity and fixture ownership. Any process termination must target only the verified QA process, never unrelated apps.
6. Preserve exact keys, ingredient balances, sale/tender counts, explicit cash/receipt review and authoritative table remainders. A passing host test is not native evidence. A passing packaged suite would still not qualify every native interruption, offline card acceptance, physical cash outcome or ambiguous printer output.

### Current evidence status

The entrypoint groups the existing tender, split and screen lifecycle suites under the native integration-test binding. It does not call normal product `main`. Guarded build/launch and the fixture-corrected native suite are now verified:

- Initial run (`/tmp/restaurants-native-qa-run-20261114.log`): failed with a semantics-handle assertion after Accessibility observation (observer interference suspected, not established), a missing Cancel control, and fixture cleanup errors. This is not a pass.
- Clean rerun (`/tmp/restaurants-native-qa-run-clean-20261114.log`): all 25 test bodies passed, but one teardown failed. The run as a whole **failed**; body success is not suite success.
- Reviewed fixture improvements: 16 focused host tests passed. Host results do not substitute for the native rerun.
- Third native run (`/tmp/restaurants-native-qa-run-fixture-20261114.log`): **passed 25 cases plus suite teardown** after the fixture fixes, in 6 minutes 33 seconds. The final log reports `+25 (tearDownAll)` followed by `+26 All tests passed!`; the extra count is teardown, not a 26th business case. No errors were reported. The QA application was stopped after completion.

This run used fake SQLite fixtures and fake cash. **Six packaged backend journal SIGKILL/relaunch boundaries also passed**, separately from the 25 cashier UI cases. Three combined actual cashier UI kill/relaunch cases have now also passed for **untabled** sales, as detailed below. Four bounded table/split cashier crash-recovery cases have also passed, as detailed below; this is not an exhaustive interruption matrix.

The temporary QA product/bundle configuration is restored after building; no deployment or shipping activation is part of this work. Independent review of the completed native evidence and unresolved preparation/disposition policy remains required before enabling ingredient checkout. Cancellation, local credit or a closed window never proves food is reusable or cash was not collected; no automatic restock or refund is introduced.


### Packaged backend journal restart evidence

`integration_test/ingredient_journal_native_restart_test.dart` and `tool/qualify_ingredient_native_restart.py` exercised the actual separate native QA process at **begun, recorded, sale, ack, no_cash and reviewed** boundaries. All six passed. The log `/tmp/restaurants-native-journal-boundaries-20261114.log` records each retained fixture path and the final six-boundary result. This is backend journal recovery in a packaged process, not six additional cashier UI scenarios.

Build the restart entrypoint with these explicit compile defines, retaining the separate QA product/bundle identity and restoring product configuration afterward:

- `--dart-define=CAVE_NATIVE_INGREDIENT_RESTART_QA=true`
- `--dart-define=CAVE_QA_SOURCE_SHA=<value printed by python3 tool/qualify_ingredient_native_restart.py --print-source-sha>`
- `--dart-define=INTEGRATION_TEST_SHOULD_REPORT_RESULTS_TO_NATIVE=false`

The restart runner does not build or install. Its required parameters are `--executable <canonical absolute path to the QA.app/Contents/MacOS executable>` and `--qa-temp <canonical existing QA sandbox tmp>`. The bundle must identify as `technology.cave.restaurants.qa`; the allowed temporary directory is `$HOME/Library/Containers/technology.cave.restaurants.qa/Data/tmp`. The runner validates executable identity before signaling its own process, checks the 2 GiB reserve, and records source/bundle evidence. Do not substitute the normal product executable or relax these checks.

All fixture databases, logs and evidence are retained for review; this workflow does not delete them. No production data, payment service, shipping gate or deployment was changed. The covered interruption cases are bounded, not exhaustive. The unresolved preparation/disposition policies described above still prevent treating this evidence as activation approval. Successful journal recovery never authorizes automatic food restocking or infers a physical refund.


### Combined untabled cashier UI restart evidence

Three actual cashier UI native SIGKILL/relaunch cases passed with fake SQLite data and fake cash. `/tmp/restaurants-native-ui-boundaries-20261114.log` records each retained fixture path and the final result:

- `ui_unpaid`: cancel the actual cash dialog, kill/relaunch, verify unknown cash outcome remains blocked, then explicitly declare no cash collected with a fake operator reason. Cancellation itself does not resolve the journal.
- `ui_recorded`: record the actual tender and pause before sale commit, kill/relaunch, retry the original request exactly once, then explicitly review the receipt and clear the reviewed cart. No second tender collection.
- `ui_receipt`: complete the actual sale until its receipt is visible, kill/relaunch, recover without new tender collection, then explicitly review and clear.

Assertions preserve the original request key, frozen basis and attached payload, exact zero-or-one sale/tender as appropriate, and exact stock totals. These three scenarios are **untabled**; the separate table/split evidence is listed below. They complement rather than replace the six backend boundaries and the uninterrupted 25-case native UI suite.

Use `--cashier-ui` on the native restart runner to select these cases; the host restart runner also supports that flag, but host execution is not packaged-native evidence. The source fingerprint now includes the cashier UI worker, so regenerate `--print-source-sha` and rebuild the guarded QA artifact when that worker changes. All prior executable/bundle, reserve, fake-data and retained-evidence restrictions remain. No activation, deployment, automatic restock or physical refund is authorized by this result.


### Table and split cashier UI restart evidence

Four actual table/split cashier UI SIGKILL/relaunch cases passed in the guarded native QA app. `/tmp/restaurants-native-table-boundaries-20261114.log` retains each fixture path and the final result. The corresponding four host cases also passed; those host results are separate from native evidence.

- `table_unpaid`: whole bill quantity 2, paying split quantity 1; interrupt before a committed sale, relaunch and resolve the cash state explicitly.
- `table_recorded`: the same partial bill with recorded tender; interrupt before commit, relaunch and retry only the original request before explicit receipt resolution.
- `table_receipt`: interrupt after the partial sale receipt is visible, relaunch and explicitly review without another collection or sale.
- `table_full_receipt`: interrupt after the full table sale receipt, relaunch and explicitly review without restoring the paid bill.

Real UI setup, process kill/relaunch and explicit resolution verify that the table and sent quantity remain 2 before commit, become 1 after partial settlement, and the table is absent after full settlement. Control table B stays unchanged. Detaching/remounting does not resurrect the paid bill. Assertions pin exact zero-or-one sale/tender, with 50g consumption for the paid partial quantity and 100g for the full bill, rather than replay deductions.

Select these cases with `--table-ui` on the restart runner, under the same separate-QA executable, bundle, fake-data, disk-reserve and evidence-retention guards. The source fingerprint includes the table UI worker; regenerate the source SHA and guarded build when it changes. These four boundaries extend coverage but do not establish an exhaustive crash, device or payment-method matrix. Automatic ingredient checkout remains OFF pending preparation/disposition policy and further release review. No speculative restocking, physical refund, deployment or production activation is introduced.


## Review-only preparation audit

The local owner/manager ingredient screen now links to Preparation review. It records an explicit unknown/unprepared/prepared/discarded observation, a needs-review or retain-recorded-consumption decision, required reason, authenticated operator, timestamp and immutable snapshot of a whole original persisted sale item. Exact operation-key retries are idempotent; changed payloads conflict. History is append-only: a later observation is another review, not an edit or additive quantity.

This is **review-only**, not a refund, cancellation, stock release or waste action. It writes no orders, tenders, balances or ingredient ledger entries and leaves automatic consumption OFF. It does not classify partial returned quantities, link a credit operation or waste movement, or identify unpaid mutable table lines. Those operational links and any positive ingredient-release policy remain unresolved. The new structured review attribution does not add structured actor fields to the existing manual ingredient ledger.

Verification for this review-only increment: 60 focused disposition, inventory, ingredient-sale and local/linked-return tests passed. This includes real AppDatabase creation/close/reopen with exact-key replay, concurrent replay/nonmutation guards, revoked actors, immutable history, cancel/double-submit/session replacement, and Arabic 360px/2× text layout. Focused analysis of the seven changed Dart files reported no issues. Independent review approved this bounded feature, not automatic-consumption activation or ingredient-release policy. These new checks are host/widget evidence, not another packaged native run.

## Dormant local loyalty parity

New ingredient checkout requests freeze local loyalty eligibility, customer/phone key and the existing loyalty settings before recipe/tender entry. The same optional context is preserved in unpaid basis, final tender, retry and sale manifest. Historical requests without it remain byte-compatible and do not invent an award from current settings.

For new contextual requests, the existing `LoyaltyCache.stampsAfterSale` formula, local card update and immutable sale-key effect marker execute inside the same SQLite transaction as the sale, ingredient deduction and table settlement. A failed transaction rolls all of these back; postcommit response loss/replay cannot redeem or award twice. This is local cache parity only: normal checkout's existing cache code and cloud replacement/reconciliation are unchanged, and those independent writers are not covered by this ingredient-replay guarantee.

Remote discount usage/order synchronization, customer-display terminal state and physical receipt/printing parity remain separate work. No remote calls, automatic printing, pricing/loyalty formula changes or shipping activation are introduced by this slice. Manual receipt reprint already exists in order history; physical output after an ambiguous printer failure must not be automatically retried.
