# Same-PC two-engine kitchen QA (source prepared, not yet run)

Dedicated entrypoint: `integration_test/kitchen_window_native_qa.dart`.
Opt-in runner: `tool/qualify_kitchen_window_native.py`.

This is a bounded self-checking native QA application, not the ordinary product
entrypoint or an integration-test suite. It must be built as the separate
`technology.cave.restaurants.qa` / `Cave Restaurants QA.app`, with
`CAVE_NATIVE_KITCHEN_WINDOW_QA=true` and the exact `CAVE_QA_SOURCE_SHA` printed by
the runner. The runner does not build, install, provision or delete anything.

Both engines independently validate the compiled/environment source identity,
exact canonical executable, owned token-marked fixture under the QA container,
and deny Dart HTTP, printer channel output and application-support path access.
These are application-level guards, not an operating-system network firewall.
The child branches before any SQLite initialization and runs the actual kitchen
window/board with the existing paired IPC. No Accounts login or real record is
loaded. The main engine creates only a minimal fake SQLite database inside the
owned fixture, then explicitly opens a movable same-screen window.

The intended assertions are: genuinely distinct engine/window IDs, original
staff/ticket rendered, child list/status command through the actual channel,
exact operation replay with one status event, main-session invalidation causing
locked IPC and cleared child rendering, explicit child closure, and unchanged
fake economic tables. Success is written only after child and SQLite cleanup.
The runner verifies full bundle identity and a fingerprint of all library Dart
files plus this entrypoint, retains artifacts, and stops only its verified owned
application PID. It has a 120-second deadline.

Four pure Python evidence-validation tests and Dart analysis pass. Native build
and execution are pending independent review and the shared build slot. Mouse,
touchscreen hardware, chosen secondary monitor placement, Arabic native rendering,
printer hardware, app crash recovery and production readiness are NOT established
by this source preparation or the proposed same-screen IPC run.
