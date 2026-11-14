# Frozen foreign payment restart qualification

The opt-in `--foreign-journal` selector reuses the existing owned-process, fake
SQLite restart harness. It does not enable automatic consumption or launch the
ordinary product entrypoint. It cannot be combined with other harness modes.

Two backend journal cases are implemented:

- `foreign_card_recorded`: an original EUR rate of 3 observes EUR 6 as USD 2
  toward a USD 4 sale. The live EUR rate becomes 9 before SIGKILL. Reopening uses
  the original key and payload, commits/replays one sale and one original EUR
  tender, leaves USD 2 due, and deducts ingredients exactly once.
- `foreign_whish_begun`: the original EUR offer and fake recipient phone/QR bytes
  are persisted, then live FX and recipient settings change before SIGKILL.
  Reopening preserves the original snapshot and unresolved journal, with no sale,
  tender or ingredient deduction. Only an explicit QA operator no-payment
  declaration resolves it; absence of a sale is not treated as proof of no money.

Both cases passed the host Flutter test-process SIGKILL/reopen runner. The failed
initial fixture run is retained; its unpaid basis decoding was corrected before
these passes. Ten native-runner guard tests pass. Both cases now also pass the
isolated packaged macOS QA SIGKILL/relaunch runner. Independent review verified
all 671 source-file hashes, immutable journal bytes, ready/completion/runner
identities, exact SQLite invariants and absence of all four owned processes.
Strict deep code-sign verification passed and QA configuration was restored.
Bundle SHA256: `25b296e1e17bd29cb01a33c580817dc05b15cd31a0539a1129d81351dae80d6e`.
Evidence is retained under `restaurants-native-foreign-lifecycle-20261114-*`.
These are two backend journal cases, not actual cashier-UI process-kill or
physical payment/hardware qualification. No gate activation is implied.

Commands:

```sh
python3 tool/qualify_ingredient_process_restart.py --foreign-journal
python3 -m unittest discover -s tool -p 'test_qualify_ingredient_native_restart.py'
```

The native runner uses the same selector with its mandatory exact QA executable
and dedicated QA-container temporary-directory arguments. Existing executable,
PID, token, source fingerprint, whole-bundle, completion and failure-marker
checks remain unchanged. Fixtures are retained. No real provider, refund,
printer, customer record or payment is involved.

## Actual cashier UI host-process follow-up

The separate `--foreign-ui --recovery-off` mode now passed two actual cashier
UI SIGKILL/reopen cases in host Flutter test processes:

- Partial-table card: actual local Send creates one logical two-unit kitchen
  ticket, repeat Send does not duplicate it, and one unit is selected for payment.
  The operator records EUR 6 at the original rate 3 toward a USD 4 sale; the
  process is killed before commit. Restart with live rate 9 and new-sale mode OFF
  retries only the original recorded request, reviews one receipt and deducts
  50g once. The payable table remainder is one; original kitchen ticket/lines
  stay unchanged, with ordered/dispatched two, payable baseline one and no
  pending dispatch. The control table stays unchanged.
- Unknown Whish: the actual original-currency payment dialog is canceled and the
  process is killed with unresolved outcome, not inferred nonpayment. After
  restart with changed live rate/recipient and new-sale mode OFF, recovery shows
  the original offer. A fake operator explicitly records an already-confirmed
  original EUR 12 transfer, then retries/reviews one USD 4 sale and one 50g
  consumption. No provider is contacted or charged.

Both passed again on the final frozen source in `restaurants-foreign-ui-final.log`,
including assertions that printer routes, jobs and attempts remain empty. The
marked SQLite fixtures remain retained. Twelve runner guard tests passed;
analysis found zero errors/warnings and one unchanged braces-style informational
notice. The existing cashier/split/mode baseline passed 21 tests separately. Earlier fixture failures remain preserved: an overlaid Pay tap,
legacy sent-counter expectations incompatible with real logical Send, Whish
option readiness, and an incorrect expected warning string were corrected.
No production code or warning was changed to make these tests pass.

This is actual cashier UI in host test processes, **not packaged-native evidence**.
The native runner has the matching guarded selector, but must be rebuilt and run
against the latest fingerprint before claiming native qualification. Automatic
consumption remains OFF. Physical payment, printing, touchscreen targeting and
multi-register operation are not covered by these two cases.

### Packaged-native follow-up on de7f176

Both `--foreign-ui --recovery-off` cases also passed in the separate guarded
macOS QA application on source `de7f1765ed63a5989ee667d17e6a6991a6ba34a1`.
The build captured all 726 source-file hashes, passed strict deep code-sign
verification and restored the normal product configuration before running.
The whole QA bundle hash is
`4dcd57b1ab8c6ebce69efff6913d21c899a9decfd5cca10b35ffc4563002f61b`.
Evidence is retained under `restaurants-native-foreign-cashier-20261114-*`, with
separate seed/verify logs, SQLite fixtures and matched ready/completion/runner
identities for each case. The bounded runner kills only its verified seed process
and stops its owned verification processes afterward.

This extends the host evidence to actual packaged cashier UI process death and
OFF-mode recovery. It does not certify real card/Whish providers, physical
cash, printers, touchscreen targeting or multiple computers. Existing startup
multi-window channel warnings remain visible in the retained logs; no warning-free
claim is made. Automatic ingredient consumption remains OFF pending final scope
review; no product deployment or activation occurred.
