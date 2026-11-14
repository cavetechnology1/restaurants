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
