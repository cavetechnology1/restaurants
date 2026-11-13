# POS personal-profile boundary: interim source correction

## Status

Historical note: the neutral correction was published as `661d1faccec99f2e4631160afdade9f64c430b48`. The separate default-off source consumer is documented in [pos-native-profile-consumer.md](pos-native-profile-consumer.md). It does not establish live native profile permission or release acceptance; the neutral unavailable state remains the default.

This is a fail-closed display correction, **not completed canonical profile functionality or customer-release approval**. The POS Account tab deliberately shows an Accounts-managed/unavailable personal profile until a separately approved native self-profile contract exists. The management button always opens `https://disabled.invalid`.

The view does not call `ensureUserProfile`, `fetchAccountProfile`, `fetchAccountIdentity`, or `fetchAccountDetails`. It displays no cached/product Auth or `users/{uid}` personal names, email, phone, provider badges, account dates, or avatar. The locally linked email is used only to determine whether this computer has linked sign-in state. Personal state is never silently retained after a failed read because the view neither reads nor stores it.

Registration refresh, signed local capacity, shop name/logo, linked shop, subscriptions, local staff, receipts, financial data and offline sales are unchanged. The separate shop card still uses its business profile, including its existing shop-logo handling. No personal editing/password form is introduced. The unavailable and offline copy is localized; the Arabic brand remains **كهف**.

## Exact native contract gap

Inspected source snapshots:

- POS `5f14323c04b7a9831241acf14270abe49b0b3294`.
- Shops `560ea9f1c9e91d21a2e0445ccd4148c8c9c8f89f`.
- Accounts `eb7c38ddb970ba87d64c4cd8438936c9ee666d12`.

At these snapshots:

1. POS `lib/core/services/cloud_sync_service.dart:403-418` configures client `cave-restaurants-desktop`, project `cave-shops`, and `/api/auth/cave/native-exchange`. `lib/core/accounts/cave_accounts_client.dart:363-388` stores a **product** session, not an Accounts owner token. `cloud_sync_service.dart:3007-3035` checks existing local product/shop bindings and native admission before returning that product token. This patch changes none of these controls.
2. Shops `functions/caveAccounts/config.js:9-12,47-50` keeps native client IDs distinct from the configured web `clientId`. `bridge.js:43-46,60-82` allowlists native exchange and stores broker-validated `brokerClientId` plus available writer/creation provenance on the session. Sign-in admission alone is not approval for the profile-read purpose.
3. Shops `gateway.js:70-80` exposes the existing **web** `/api/auth/cave/profile-self-v1` route with exact product Origin and `X-Cave-Request` checks. `productSelfProfile.js:112-121` chooses `config.clientId`, and `:17-28,30-75` requires the exact `product-self-profile-v1` purpose approval, matching client/project/service identity, custom product bearer, revocation/expiry, account mapping, broker client, source credential generation and creation provenance. POS must neither spoof the web Origin nor substitute its token into that web-client proof.
4. Accounts `server/product-self-profile.ts:151-168` independently requires an enabled matching `productClients/<clientId>` record and explicit `productProfileReaders/<clientId>` approval for the existing service identity, product and project. `:189-279` binds source-to-central mapping, policy, central session, deletion/write fences and canonical profile. `:337-380` requires the retirement adapter and session provenance, performs pre/post retirement and source checks, and returns only the validated projection. Existing sign-in/status permissions do not substitute for these checks.
5. The projection is version 1 with `displayName`, optional `displayNameAr`/structured `names`, `profileVersion`, and a bounded inline WebP avatar or explicit unavailable avatar. It contains no email/phone/provider facts, banner, arbitrary URL or owner-media authorization. `server/product-self-profile-avatar.ts:35-51` keeps central avatar access server-side and private.

A distinct **source-only** native relay can be designed around the existing verified native bearer, exact configured client/session provenance and existing server service transport, without creating new credentials. However, it still needs an explicit, separately reviewed native profile-purpose contract/approval on the source and Accounts sides. Merely adding `cave-restaurants-desktop` to a sign-in allowlist, reusing the singleton web purpose record, or changing `config.clientId` is not sufficient. No live approval, registrar record, scope, claim, credential, permission, deployment or endpoint call is part of this patch.

A future client must consume that reviewed contract, fail closed on absent/invalid/stale/session-switched results, bound response/avatar size and lifetime, suppress redirects and legacy fallbacks, and clear personal display on sign-out/background/offline/revalidation failure. It must not call Accounts owner `/account/media` using a product token.

## Separate release gates left unchanged

- Native canonical personal-profile read is unavailable in this patch. The source-only relay/approval contract and authorized deployment/configuration must be completed and verified separately before claiming it works.
- `CAVE_ACCOUNTS_ENABLED` remains false by default. Legacy cloud-service personal mutation/provisioning methods and legacy sign-in paths are not removed by this bounded UI correction. AccountTab no longer invokes them. Release-mode and legacy-writer retirement require independent review.
- Existing token/session/offline business access after central deletion is a separate launch gate. This patch neither claims nor changes global product-session retirement.

## Local verification

Only synthetic tests and existing installed dependencies were used. No signed-in UI, real provider, real user record, native installer, signing, package download, deployment or cloud configuration was used.

- `flutter test --no-pub --concurrency=1 test/account_activation_test.dart test/account_browser_refresh_test.dart test/account_naming_test.dart`: 16 passed.
- The same 16 tests with `--dart-define=CAVE_ACCOUNTS_ENABLED=true`: 16 passed.
- The focused suite plus existing `test/offline_cloud_test.dart` and `test/central_accounts_continuity_test.dart`: 31 passed.
- Focused `dart analyze` over all six changed Dart files: no issues. Formatting check for the changed widget/tests and `git diff --check`: passed.

Coverage includes no legacy personal reads/writes from the Account view, neutral avatar/header, no fallback personal facts, browser-return/manual refresh, queued refresh, English/Arabic copy, Accounts-only browser URL, offline shop display and verified local capacity, sign-out cancellation/confirmation, and unavailable profile behavior independently of activation. These focused checks do not replace full-app/release verification.
