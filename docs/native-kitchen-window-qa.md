# Same-PC two-engine kitchen QA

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

## First native attempt (2026-11-14)

The separate QA bundle built and passed strict deep signature verification. The child produced real IPC/status and rendered session-lock markers, but the run did not complete and is **not a pass**. Investigation identified that the installed macOS window_manager `destroy()` calls application termination; the child handler now uses window-only `close()`. The runner also now waits a bounded three seconds for the spawned process to acquire the exact expected executable identity, while retaining exact checks before signalling and throughout execution. Persistent mismatch never authorizes a signal. Seven pure runner tests pass. Original failure artifacts are retained; native survival must be verified in a fresh run.


## Verified bounded native pass (2026-11-14)

A fresh separate QA build at source `804d9b7d3a9ad7802e3762e5e781f6d6ddf43b96` passed the actual same-PC two-engine run after the child-close fix. Independent review matched all 688 recorded source-file hashes and the complete bundle manifest. Strict deep code-signature verification passed. AppInfo and Podfile.lock were restored unchanged.

- Source fingerprint: `338460787335af68e88237939b0621c7c1996700e32663565a5f045a6c74d555`.
- Bundle SHA-256: `90053730787c662d3728dfc99c8e99524361e224d95a92b185d12fbc4d01adbc`.
- Actual distinct main/child window IDs were verified. The child rendered the original fake staff/ticket, sent status through the real paired IPC and replayed the same operation without a duplicate transition.
- Main-session invalidation locked IPC and cleared rendered child ticket data. Closing the child left the main engine alive to verify its disappearance and write completion.
- Two status events mean initial queued plus one preparing transition. Six fake economic tables remained unchanged; both engines recorded zero guarded network, printer and product-path calls. The child did not open SQLite.
- The runner stopped its verified owned PID 4771 with exit -15 after completion. Failure and success fixtures are retained separately; no production deployment or ingredient activation occurred.

The successful log retains one startup plugin invalid-engine-handle warning before engine initialization. This is a functional qualification pass, not an error-log-clean claim. Physical touchscreen operation, placement on an actual secondary monitor, Arabic native rendering, printers, application crash recovery and complete release readiness remain outside this run.

## Customer-preview closure regression (source prepared)

The same isolated executable can separately run `--customer-preview ipc` and
`--customer-preview native`. These modes do not initialize SQLite. They start
an actual fake customer-preview child, verify its rendered content and paired
IPC, then exercise either the till's production close handler or a QA-only
child call to native `windowManager.close()`. Both require actual child removal
and continued parent-window existence/rendering before a success marker.
This is not a physical titlebar click, kiosk prevent-close qualification, or
secondary-monitor test. No native pass is claimed until retained run evidence
exists. The runner removes inherited screenshot-output environment settings.

The production correction replaces process-wide `destroy()` with window-only
`close()` for authorized IPC closure, and removes the preview native-close
listener's redundant destruction. macOS already completes a permitted preview
close; kiosk mode retains its existing prevent-close guard.

## Customer preview qualification, 2026-11-14

On source `49b1291f85ec008b3362cf4b521282b36622fbd7`, the dedicated
QA bundle passed three actual paired-engine runs: preview IPC close, preview
native-delegate close, and the existing kitchen-window regression. Both preview
modes verified the child disappeared while the original parent remained rendered;
no product database was opened and guarded network, printer and product-storage
calls remained zero. The kitchen regression again verified the paired ticket
transition/retry and staff-session lock. Owned test processes were cleaned up.

The first native-delegate attempt failed before close because the QA main engine
had not registered its bidirectional control channel. The failure was retained;
the harness now registers both engines and requires a token-bound handshake in
its evidence. Assertions were not removed. The final bundle manifest SHA-256 is
`2695a357e3083294994e64b1ec6203a3524c584b8b473e9f20c331a0334df6d0`,
with 691 source files recorded by the build wrapper. Logs and manifests are
retained locally under the `restaurants-native-customer-preview-paired-20261114`
QA evidence prefix. Strict deep signature verification passed.

The existing initial invalid-engine-handle plugin warning remains before engine
startup; this is a functional pass, not an error-log-clean claim. These are
isolated fake preview/chef windows, not physical titlebar/touchscreen,
secondary-monitor, fullscreen kiosk or printer qualification. Ingredient
consumption activation and unrelated release gates remain unchanged.

## Main-board acceptance mode

`--main-board` is exclusive with preview modes. It mounts the actual local
kitchen board with fake SQLite/provider overrides. The printer factory throws
and counts if called. QA activates the actual widget callbacks to open the
first-print confirmation and cancel it, then checks zero attempts/discovery.
It appends an owner-authorized disabled kitchen route and a second ticket,
checks its screen-only status and absence of a print action, and opens the
real chef window through the board's named-staff confirmation. The child then
performs the existing exact-key transition/retry and session-lock checks.
The main engine verifies child closure, three total status events (two sends,
one transition), one frozen print job, zero attempts, unchanged fake economic
rows and zero printer/network/product-storage calls.

This uses programmatic activation of actual widget callbacks, not a physical
pointer/touch event or printer. Route disabling uses the real queue service,
not a Settings screen exercise. The provider scope is unmounted/disposed before
its fake database closes. No native result is implied by source analysis or
runner evidence-validation tests.

### Verified native main-board run, 2026-11-14

Source `9e88ab3b6a17f63b43731ff864a527967589a7b2` passed the actual
main-board mode and a separate paired-chef regression. The signed isolated QA
bundle manifest SHA-256 was
`fa8d0047e4d7f002f7d03b3ffb4f723b44a0043c2af7d91e52783a07ceb2b1f0`;
709 source files and unchanged source/bundle identities were recorded.
Main-board evidence includes two distinct window engines, canceled print
confirmation, screen-only ticket, zero output attempts/discovery requests,
three logical ticket events, session lock, child close and unchanged economic
sentinels. Both owned processes exited and were independently verified absent.

Evidence remains under the local `restaurants-native-main-board-20261114-final`
prefix and two marked QA fixtures. The initial plugin invalid-engine-handle
warning remains, so this is a functional acceptance pass rather than clean logs.
The Dart debug VM service is local; zero network counts refer to guarded app
HTTP calls, not an operating-system network-isolation claim. No physical
printer or touchscreen was accessed. This does not qualify the newer floor-plan
service-state controls natively: those currently have fake SQLite/widget tests.
