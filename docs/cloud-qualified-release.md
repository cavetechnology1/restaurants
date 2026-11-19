# Optional native Cloud release composition

Source checkpoint: 2026-11-19. This is an explicit source configuration lane,
not a deployed endpoint, Accounts registration, merchant acceptance, customer
artifact or permission to activate one. Existing isolated beta bytes remain
offline and unchanged. Essential table, local kitchen and cashier work stays free and offline.

`CAVE_NATIVE_CLOUD_MODE` has exactly three values:

- `disabled` (default): `CAVE_NATIVE_CLOUD_PROFILE` must be empty and the settings
  route constructs no Cloud runtime. The old setup boolean alone does not enable it.
- `development`: an explicit nonrelease opt-in with an empty profile; the separate
  `CAVE_NATIVE_CLOUD_SETUP_ENABLED=true` is also required. Existing manually injected
  development transport/runtime constructors keep their header-optional protocol.
- `qualified-release`: requires the separate `cloud-customer` build purpose,
  setup boolean, validated profile and independent 64-hex
  `CAVE_RESTAURANTS_CLOUD_ACCEPTANCE_SHA256`. A profile/digest is provenance bookkeeping,
  never proof of actual approval or a paid license.

The qualified profile JSON has exactly `schema` (integer 1), `mode`
(`qualified-release`), `target`, `targetBinding`, and `qualificationSha256`
(64 lowercase hexadecimal characters identifying separately reviewed evidence).
There are no credentials, bearer grants, provider receipts or checkout URLs.
The target has exactly these fields:

| Field | Contract |
| --- | --- |
| `schema` | Integer 1 |
| `project` | Explicit backend project identifier |
| `database` | Explicit database identifier, including `(default)` |
| `namespace` | Full `cloud_tenant_sets/<bounded identifier>` path |
| `publicOrigin` | Canonical HTTPS Cloud origin, without trailing slash |
| `accountsOrigin` | Separate canonical HTTPS Accounts issuer origin |
| `accountsAudience` | Cloud-to-Accounts managed receiver HTTPS audience |
| `protocol` | `cave-cloud-commercial-v1` |

`targetBinding` is SHA256 of UTF-8 compact JSON with lexicographically sorted
keys: `accountsAudience, accountsOrigin, database, namespace, project, protocol,
publicOrigin, schema`. It excludes app/source/build revision and evidence hash.
The Cloud helper's exact fictional qualification target is a Dart golden test;
its digest is `13db106e627281a573b0eeecd145dc113e0ee69ea91a6072d58b1033830954e7`.
Target matching does not replace TLS or current Accounts authorization.

Every qualified catalog, installation/context, commercial and entitlement request
sends `x-cave-cloud-target` with its expected digest. The qualified Cloud adapter
rejects missing/foreign request targets before database/admission/domain work, so
a same-origin namespace change cannot apply an old target's command. Every response
must carry exactly `x-cave-cloud-target: <configured digest>` before its body is
consumed. Missing, folded/foreign or ambiguous headers fail closed. Redirects are
still forbidden. The native grant audience is always the target public Cloud origin. The target
`accountsAudience` binds the server-to-Accounts managed backchannel receiver only;
it is never a native grant audience. The Accounts broker uses the separate Accounts
issuer origin and the public Cloud grant audience and does not expect this Cloud response header.

All four private recovery families (installation, organization creation,
enrollment and commercial commands) live below
`cave-cloud-native/<product>/<targetBinding>/`. Qualified record schemas also store
the target and compare it on reopen/replay. The commercial scope/intent identity
includes it. Different backend namespaces cannot reuse pending writes; copying
legacy or foreign bytes into the new path fails closed. There is no automatic
adoption/migration or deletion of older attempts. Source/evidence upgrades for an
unchanged target retain exact IDs, generations and commands.

`cloud-customer` keeps the old canonical Firebase/Shops Accounts flags false;
online identity uses the separate native Cave Accounts broker. It rejects beta,
offline, legacy Shops, restaurant, QA and old acceptance digests. Beta and offline
purposes forbid even a dormant non-disabled Cloud mode. The entrypoint checks
before Flutter, SQLite, vault or service startup; AOT does not remove these guards.
Existing canonical/offline packagers do not silently fall back to this lane.
Actual Cloud customer packaging still needs a separately reviewed acceptance
record/tooling and exact artifact qualification; no new build was activated here.

Focused tests cover the source intent, target mismatch before response consumption,
separate Accounts routing, all-family restart/upgrade persistence and cross-target
refusal. This establishes source behavior with fictional inputs, not live merchant
settlement, a signed offline paid license, OS power-cut persistence or deployment.

### Explicit Cloud-edition authority isolation follow-up

The explicit native Cloud request and `cloud-customer` edition do not inherit cached Shops/legacy RSA or permanent-registration capacity, including when native paid delivery is OFF. The actual shared LicenseService/AuthService composition receives a disabled typed Cloud authority in that lane; free owner plus one employee remains available without cache, legacy TrustedClock, native custody or network reads. Legacy status/capacity readers return only the free baseline. Pure verification utilities remain distinct: valid historical signatures are not relabeled unsigned or revoked, cached bytes are retained unchanged, and the unchanged default/archived/explicit legacy edition keeps its existing allowance policy.

The new `cloud_lane_legacy_isolation_test.dart` uses actual temporary SQLite, an armed read trap on old license/registration/clock preferences, the real shared provider and AuthService, and exact retained-cache comparisons. Each product passed three cases under an explicit development Cloud request and three under the public fictional qualified Cloud-paid-OFF define fixture. Existing employee/registration/status and typed-paid AuthService cohorts remained green in default and explicit legacy modes (23 cases per POS mode;30 per Restaurants mode). Both narrowly changed source/test analyzers reported no issues. The Restaurants valid legacy-domain signature is generated with an ephemeral test key; its production verifier remains unconfigured and continues to reject the copied POS registration fixture. These define files are source-test inputs, not acceptance records, native builds or live activation.
