# Offline local printer routing and output audit

The local print queue is reachable from Settings as a separate owner/manager page. Opening it only reads the audit; printer discovery requires an explicit action. Discovery capabilities are scoped to the current session and screen. This queue is separate from ordinary receipt output; the later cashier selection-safety increment is documented below.

Owners/managers choose exact OS printer-queue identities separately for cashier and kitchen jobs. These identities are not physical serial numbers. Cashier routing here applies only to this audited queue, not the existing receipt path. A kitchen route can be disabled for future tickets to use the chef screen only. Route revisions and prior jobs are immutable; changing or disabling a route never redirects existing jobs.

New local kitchen tickets atomically record either a frozen print job (original ticket contents and chosen route) or a board-only decision. Existing legacy tickets are not retroactively queued. A failed transaction cannot leave food dispatched without its intended print record. Food dispatch never invokes hardware. The kitchen board exposes a separately confirmed first-print action to staff with existing selling permission. Configuration and reviewed reprints remain owner/manager-only.

Every output attempt is durable before preparation or submission. The exact-device adapter renders the versioned canonical ticket using bundled fonts and revalidates the selected device, current session and original ticket immediately before output. Missing, duplicate or unavailable OS queue IDs fail closed with no alternate printer, heuristic, system dialog or file fallback. Cancellation during awaited preparation prevents output. A cancellation after the final check cannot undo physical submission.

A false/failed/lost callback or crash leaves an unknown outcome. A successful callback is labelled `submitted_not_confirmed`, not proof of paper. Neither startup nor repeated Send automatically retries printing. Further attempts require the original attempt reference, an explicit possible-duplicate acknowledgement and a reason. A canceled kitchen ticket is blocked from output, including through manager review. No refund, restock, preparation or financial outcome is inferred from printing.

Canonical ticket JSON is frozen. Rendered PDF bytes can differ across renderer/application versions; unsupported schema versions fail rather than guessing. Bundled Arabic/mixed-script rendering is tested without live hardware. Bounded oversized documents fail visibly rather than truncate. The PDF format does not establish thermal cutter or printer-model compatibility.

The queue requires one main-process database authority. In-flight coordination is not a cross-process/multi-computer guarantee. Review is paginated. Captured-session checks protect navigation and role changes; retired adapters cannot emit later.

Qualification covers fake SQLite transactions, old-route schema upgrade, disable/re-enable, replay/reopen, canceled/unknown outcomes, fake exact-device adapters, bundled-font rendering and widget actions. No real printer has been invoked for this work. Physical paper, printer-model and touchscreen qualification remain outstanding. Ingredient activation is unchanged; see the separate receipt-selection qualification below.

## Verified integration checkpoint

The final frozen 15-file regression run passed **121 tests** in 44 seconds;
analysis of all 18 changed Dart files was clean. Coverage includes the actual
manager/settings and staff kitchen-board widgets, atomic dispatch/print linkage,
legacy immutable-route migration, file reopen/unknown outcomes, exact-device
fake adapters, bundled Arabic PDF rendering, existing cashier full/split flows,
projection, settlement, recovery and chef-window contracts. Independent source
and test review approved this bounded integration. Earlier async test-fixture
failures are retained; deterministic real-SQLite waits and disposed-scope
fail-closed handling were corrected before the passing combined rerun.

This checkpoint is automated fake-data/widget qualification. No physical device
was discovered or printed to, and it does not establish new packaged-native
printer UI or hardware acceptance.

## Cashier receipt selection safety

The existing ordinary receipt path remains separate from the durable kitchen queue. Hardware settings now persist a versioned receipt selection: deliberate Auto, or an exact operating-system printer queue ID with its display name. Existing name-only selections are accepted only when discovery returns exactly one available matching device. A missing, duplicated, or unavailable explicitly selected queue does not fall back to another printer or the OS dialog. Legacy kitchen/station name preferences remain compatible.

Receipt submission is not evidence that paper emerged. A failed or uncertain direct call never triggers a second physical path automatically. Local PDF/image export is reported separately from printer submission. Intentional Auto may use its existing initial OS-dialog path only when no direct output was attempted and no export was produced. Checkout accounting is not replayed on printing errors. Session changes are checked before output; physical uncertainty after dispatch still requires operator review.

Fake-adapter regression covers exact selection, unavailable/ambiguous devices, discovery failure, uncertain output, intentional Auto, saved preference readiness, and legacy kitchen/station compatibility. No physical printer has been qualified by these tests.
