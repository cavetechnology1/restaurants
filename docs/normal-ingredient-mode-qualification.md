# Normal ingredient-mode wiring qualification

Shipping ingredient availability remains OFF. This checkpoint qualifies the real
manager settings/provider/adapter path in an isolated QA artifact; it does not
choose a production platform or enable existing installations.

## Isolation

Only the conjunction `CAVE_NATIVE_INGREDIENT_RESTART_QA=true` and
`CAVE_QA_INGREDIENT_ACTIVATION=true` exposes capability for these tests. Ordinary
`lib/main.dart` rejects either flag before binding, database, authentication or
secondary-window initialization. The existing separate QA entrypoint still
requires its exact QA executable/bundle, source fingerprint and owned temporary
fixture. No capability, requested/enabled state or checkout adapter overrides
are used by the new `--activation-ui` scenarios. Fake database/user boundaries
and disabled shift fixture are retained; no provider or physical hardware runs.

## Verified lifecycle

Both unknown-cash and committed-receipt cases begin with missing preference OFF.
The actual manager screen enables the persisted request, and normal providers
activate the checkout path. SIGKILL/relaunch preserves ON and the original pending
journal. The manager cannot disable while unresolved. The original operator
explicitly resolves unknown cash as no cash collected, or reviews the committed
receipt. Only then does the actual manager screen disable the saved request;
normal providers report OFF. The first case leaves zero orders, the second one
order and one ingredient consumption. No direct preference edits manufacture
these transitions.

Both cases passed host process tests and the separate packaged macOS QA app.
Native evidence covers base `5a1480f85db2613548598ad52b51e463141fd4bb` plus the
recorded source diff, all 727 source-file hashes and matched ready/completion/
runner identities. Bundle SHA256:
`173e9ba6a36f9776b2eab001bbd80627b24ae26f892f21ec7190b7c41bf29768`.
Logs/manifests are retained under `restaurants-native-mode-wiring-20261114-*`.
Strict deep signing verification passed; normal configuration was restored.
Owned-process cleanup is supported by successful runner finally/wait completion,
not an independently collected process inventory.

Four compile-flag combinations each passed two guards: neither, restart only,
activation only and both. A real saved ON preference cannot override unavailable
capability; ordinary main refuses test flags before startup. Thirteen runner
selector/evidence guards and twenty default-build settings/mode/permission tests
passed, including Arabic narrow/large-text confirmation. Analysis reported zero
errors/warnings and two braces-style informational diagnostics in the QA worker.
Earlier fixture readiness failures were retained; bounded widget pumping replaced
an inappropriate blocking future wait without removing exception assertions.

## Availability decision still separate

Evidence is for a single-PC macOS local database with manual cash/card/Whish and
customer due, not live payment processing, other operating systems, multiple
registers or physical printer/touchscreen targeting. Screen-only offline use does
not require those optional hardware/cloud capabilities.

The manager confirmation now discloses that original-operator recovery is required,
accounting base/precision changes or insufficient stock can block completion, and
refunds never automatically restore ingredients. Waste/adjustments remain explicit.
These deliberate fail-closed limits must not be described as automatic recovery.
Choosing a production availability/platform policy remains separate; this change
does not make that product decision or deploy anything.
