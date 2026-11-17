# Native Cloud qualification checklist

Status: source implementation and synthetic tests only. This checklist does not
activate a native client, publish a binary, authorize production settings, or
certify a paid plan. Full end-to-end acceptance follows overall implementation.

## Fixed protocol and identity

| Product | Accounts public client | Cloud resource prefix |
| --- | --- | --- |
| POS | `cave-pos-native` | `/native/pos/v1` |
| Restaurants | `cave-restaurants-native` | `/native/restaurants/v1` |

Issuer: `https://accounts.cave.technology`. Audience/resource origin:
`https://cloud.cave.technology`. Accounts public JSON calls use
`/api/native/cloud/session-launch-v1`, `session-redeem-v1`, and
`session-revoke-v1` under the same prefix. The system browser visits
`https://accounts.cave.technology/authorize/native-cloud?launch=<launchId>`.
Callback is exactly `http://127.0.0.1:<ephemeral-port>/auth/cave/callback`,
port1024–65535. No arbitrary callback, embedded client secret, product Firebase
identity, Cloud Firebase Auth, browser cookie on native JSON/Cloud requests, or borrowed web token. Legitimate
Accounts sign-in in the system browser may use its own existing session cookies.

The app stores native tokens only in memory. Non-secret local organization,
installation and subscription intents are not evidence of authorization.

## Server prerequisites before any pilot

1. Review and mount a separately gated Cloud native runtime composition. The
   current native catalog factory is source-only/unmounted. Route only the fixed
   product prefixes above to `/commands` and `/entitlement`; use the fixed
   route-to-client mapping, not caller-selected authority. Do not expose the
   existing public draft-only service's private-full command surface.
2. Configure server-to-server Accounts admission at
   `/api/internal/native-cloud/session-admission-v1` using reviewed managed OIDC
   identity/audience. No workload credentials belong on the desktop. Confirm
   namespace, current central session, organization membership and installation
   binding checks on each action. Native HTTP omits Origin and Cookie.
3. Accounts registry `nativeCloudSessionClients/<clientId>` needs reviewed exact
   client/product/audience, `enabled:true`, `accountsOnly:true`, and one explicit
   pilot `allowedSubjects` central UID. Missing registrations deny. Registration
   creation and security configuration require separate approval.
4. Accounts backend `CAVE_NATIVE_CLOUD_SESSION_ENABLED` and UI
   `VITE_CAVE_NATIVE_CLOUD_SESSION_ENABLED` remain off. Existing reviewed service
   identity/audience/mode/AppCheck configuration must be explicitly validated,
   not inferred or replaced. Review ingress, rate/abuse and cost controls before
   activation. Logical expiry is not physical TTL cleanup.
5. Use a synthetic organization/catalog and isolated test records. No production
   subscription, payment, refund, paid-right activation or customer data is
   required to qualify connection and pending-request behavior.

## Desktop build and OS acceptance, not yet executed

`CAVE_NATIVE_CLOUD_SETUP_ENABLED` defaults false. The implementation permits it
only in non-release desktop builds and rejects release/web/mobile activation.
Do not remove that guard merely to make an installer. First qualify a supported
OS development build; release enablement and signing/packaging need separate
review after acceptance. Test each supported release OS, not just Flutter mocks.

- Clean local profile with networking disabled: launch, create first local shop,
  complete a synthetic sale, restart, verify quantities and ledger exactly once.
  No signup, Cloud organization or network request may block free POS use.
- Online explicit Connect opens the real system browser; approve the correct
  product and exact loopback destination. Verify callback/state/PKCE, denial,
  timeout, closed browser, occupied port and cancellation without late navigation.
- Discover only current memberships; label partial index coverage. Explicitly
  choose/create organization and bind installation. Declining must perform no
  bind/enrollment. Tenant switch and expired/revoked session cannot reuse old UI.
- Read actual catalog; explicitly request a synthetic pending plan, reconcile
  uncertain response using saved IDs, cancel pending, and prepare a fresh request
  only after a new canceled-status read. No automatic charge or paid access.
- Run negative probes for wrong client/audience/product route, reused authorization
  code, invalid PKCE/state, forged local UID and cross-organization/installation
  access. Each must fail without granting access or changing another scope.
- Disconnect checks actual remote revocation. Navigation/stop-waiting only clears
  local authority; an already-issued grant may last until expiry. Restart requires
  a new connection while non-secret intent IDs remain stable.
- Exercise shutdown/reopen and installer filesystem behavior. Current persistence
  is qualified only for one isolate and an app-private path, not power-cut or
  multi-isolate durability. A local write may finish after timeout/logout; recover
  the saved intent rather than blindly rotating identifiers again.

## Qualification evidence and teardown

Record exact source and build hashes, OS/version, test timestamp, result and
redacted diagnostics for each acceptance case. Do not record tokens or customer
data. At pilot end, verify grant revocation and, only under the relevant approval,
disable pilot registrations/configuration and clean up owned synthetic records.
Unconfirmed revocation or incomplete teardown must be reported, not assumed.

## Still separate from this pilot

Verified paid settlement, signed offline entitlements, paid-feature enforcement,
real payment races, release installers and power-cut acceptance remain separate
implementation/qualification gates. Pending/canceled unsigned status does not
provide a paid license. Free offline operation must remain independent.


### Pending generation fencing
Native pending accepts require a server-observed installation generation. Before
sending, the client durably pins the exact plan, revision, subscription and
generation in a non-secret app-private attempt file. Restart/uncertain retry
reuses that descriptor, never rebasing to a newer generation. Malformed records
and surviving temporary files fail closed. A stale generation after cancellation
is rejected server-side; cancellation does not reset it. These files are
single-isolate storage with no claimed power-cut or multi-isolate guarantee.
Free offline usage and default-off native setup are unchanged. No payment or
paid entitlement is initiated. Live desktop/transport qualification is separate.
