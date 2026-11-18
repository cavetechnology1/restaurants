# Explicit isolated-beta candidate intent

This is an additive candidate build lane, not native acceptance or distribution
approval. Existing canonical and offline-customer packaging is not modified.
Validation-purpose POS binaries remain non-distributable.

A release-mode beta must set `CAVE_RESTAURANTS_BUILD_PURPOSE=isolated-beta` and
`CAVE_ISOLATED_BETA=true`. Explicit beta purpose without the beta channel fails.
All nine online/QA flags rejected by IsolatedBetaRuntime must be false. Both
`CAVE_POS_RELEASE_ACCEPTANCE_SHA256` and
`CAVE_POS_OFFLINE_ACCEPTANCE_SHA256` must be empty; they cannot be repurposed.
Debug beta fixtures may omit release purpose. Other canonical behavior is unchanged.
Native bundle identity and private-storage proof remain separate bootstrap checks.

The source-only compilation tests exercise constant intent validation without
initializing Flutter, plugins, credentials, database or network. Synthetic pass
output is never acceptance evidence for an app.

A future dedicated builder must verify clean reviewed source, configuration,
locks and source-test evidence before constructing a candidate. It must inspect
actual bundle identity, flags, architectures, minimum OS, signature/entitlements
and produce an immutable bundle manifest. Actual native acceptance is recorded
against those exact bytes afterward. A separate packager must reject missing,
mismatched or stale acceptance, changed bytes and non-beta intent. It must archive
the accepted app without rebuilding it. No pre-build native acceptance digest is
invented and no canonical preflight is bypassed by reusing its schema.

No builder, packager, native run, signing, upload or release is implemented by
this intent change. Ad-hoc/unsigned is not Developer ID signing or notarization.

The current Restaurants tracked tree has no canonical macOS release/offline
packager or POS IdentityBuildPolicy. This beta-only helper does not invent parity
with POS packaging gates or impose a new policy on non-beta Restaurants builds.
A separate Restaurants beta builder/acceptance/package lane remains to implement.
