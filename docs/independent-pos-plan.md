# Independent retail POS release boundary — 2026-11-13

User decision: POS has not been deployed. No customer migration or data transfer
is needed. Preserve existing test records and previous integration work, however.

Cave Accounts remains the identity source for optional online services. The
free local POS must start and sell without Accounts, Shops or Firebase.
The existing Firebase Hosting project is `cave-restaurants`; Safari verification showed
its Firestore database has not been created. Do not blindly replace the legacy
project ID: its functions, rules and subscription contracts do not exist there.

## This increment

Default retail build disables all legacy CloudSyncService REST dispatch and
token admission, saved Shops links, sync scheduler, remote help refresh, legacy
proxy selection and cloud license maintenance. Shops settings/account/billing
and connection controls are hidden; old deep links go to local owner settings.
Saved preferences and business records are not deleted. Protocol code remains
on the prior branch and can be exercised only by explicit test build define
`CAVE_POS_LEGACY_SHOPS_ENABLED=true`; never set it for retail release builds.

This does **not** implement independent sign-in or plans. The current account
and billing screens are legacy Shops screens, so remain hidden until replacement
services are qualified. No backend provision/deployment was performed.

## Remaining

- Separate POS SaaS contract: organization/register/branch identities, plans only
  (no add-ons), signed entitlements, renewals and a free offline baseline.
- Register POS as a distinct Accounts product; no duplicate profile system.
- Confirm database region/cost policy and provision only with proper authority.
- Extract restaurant product/UI while preserving shared tested foundations.
- Native and full regression tests, old beta checkout reconciliation, release.
- Shops integration deferred, not revived implicitly by POS authentication.

## POS-native application boundary (second increment)

`PosOnlineService` is an application interface, not an invented or deployed
Accounts API. Its unprovisioned adapter returns only the free offline baseline
and cannot perform HTTP, purchases, sign-in, linking or record changes. Settings
now contains a distinct read-only POS account/plans availability page in English
and Arabic; the legacy screens remain disabled. No paid pricing or feature
assignments have been invented. This is scaffolding, not completed SaaS.

### Required contract before enabling online services

- Identity: Cave Accounts subject and canonical profile remain authoritative.
  POS must validate the Accounts-issued session through the approved existing
  product registration/exchange contract, not store another password/profile.
- POS business scope: organization ID, branch ID and register ID belong to POS.
  A Shops ID is not any of these. Backend authorization must bind the current
  subject to each operation's organization and role; never trust a submitted
  organization ID alone. Existing local records do not need transfer.
- Plans: POS-owned catalog and subscription records only. No add-on entities,
  payment-provider integration or price placeholders. A verified server-issued
  entitlement may unlock a qualified plan; client plan selection cannot.
- Offline: optional sign-in, no account prerequisite for baseline sales. Online
  outage or paid expiry must not erase records or block the free baseline.
  Signed entitlement expiry/renewal needs explicit tests before paid rollout.
- Integration: POS authentication cannot implicitly link Shops or enable sync.
  A future Shops adapter must be separately scoped and opt-in.
- Enablement gate: backend/API registration, costs/region decision, authorization
  rules, server tests and offline recovery tests are still outstanding. Wire
  the availability page to live service status only when this gate passes.

### Restaurant extraction safety assessment

Do not simply force restaurantModeProvider off: it preserves access to open
restaurant tabs. Gate both AppShell navigation and direct Tables/Kitchen routes,
remove restaurant choices for new staff only, and preserve existing roles,
backups, schema/history and open-bill recovery. Review table arguments into POS
and restored restaurant settings. Fork Cave Restaurants before removing its UI;
no restaurant data or workflow has been removed in this increment.
