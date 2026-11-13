# POS native canonical profile consumer

## Source-only status

This successor builds on the published neutral profile boundary at `661d1faccec99f2e4631160afdade9f64c430b48`. It consumes the frozen Shops `docs/native-canonical-profile.md` contract (SHA-256 `8915985661d2b62c70b2f0aeed8de66ce2425d9cc5fa698dfa4232f02670088a`). It is **not deployment, purpose approval or customer-release acceptance**.

Both existing `CAVE_ACCOUNTS_ENABLED` and new `CAVE_POS_CANONICAL_PROFILE_ENABLED` must be true for this optional read path. Both default false. The new source flag does not authorize profile access. Separate, exact native source and Accounts profile-purpose approvals, deployed routes, mandatory retirement/provenance support and independently verified live acceptance remain prerequisites. No grant, registrar record, IAM/security setting, credential, release binary or deployed endpoint was changed or contacted here.

## Read and display boundary

- The service reads only the already-bound current `cave-shops` product session. It checks the stored product UID and existing linked-shop binding before and after the remote operations. Generation/revision changes cancel the result. It never renews credentials, extends admission, writes a profile cache or calls an owner endpoint.
- The reader locally rejects malformed, wrong-project, wrong-subject, non-custom, tenant-scoped or expired source tokens. These checks are defensive; server verification and exact purpose/session/mapping/provenance/retirement authorization remain authoritative.
- It sends `POST https://disabled.invalid` with JSON `{}`, `X-Cave-Request: 1`, and the product bearer. It explicitly requests identity encoding, omits `Origin`, nominates no UID/project/client/session, follows no redirects, accepts only JSON and bounds each response to 131,072 bytes and the whole read to ten seconds.
- Success accepts only the version-1 minimal canonical projection: validated names, profile version and inline WebP avatar or explicit unavailable avatar. Unknown owner fields, URLs, banners, malformed/oversized names and avatars are rejected. Avatar framing and canonical base64 are checked, with a 65,536-byte bound. Native decoding is requested at 128 by 128 pixels; there is no avatar URL fetch.
- After the projection, the same still-current bearer requests the existing `/api/auth/cave/session-status` receipt. The reader checks exact own UID/state, bounded original source-session lifetime and elapsed request time, then rechecks the local session. Token expiry, local token expiry, source receipt deadline and a conservative 60-second display ceiling all bound the result. There is no new lease or assertion that source-token refresh proves central-session lifetime.
- Time moving backward or an observed expiry permanently invalidates that in-memory projection. A monotonic stopwatch prevents wall-clock correction from extending its lifetime.
- The Account view clears personal display when refreshing, offline, backgrounded, signed out, disposed, locally invalidated or expired. Late results after those transitions are discarded. No legacy name/photo/email/phone/provider metadata is a fallback. Management continues to open Accounts only.
- Existing Accounts-client notifications are display invalidation only: they announce local writes/cancellation/sign-out/discard and carry only the product project ID. They do not alter claims, grants, token exchange, vault keys, auth decisions, product-session duration or business data. A process-local revision protects asynchronous binding reads from those changes.

A successful projection is a bounded snapshot, not an ongoing central authorization claim. This feature does not solve product-session/offline business access after central deletion, nor retire unrelated legacy personal mutation methods. Those remain separate release gates. After the conservative display deadline, the Account view honestly shows unavailable until a new explicit/lifecycle refresh succeeds.

## Synthetic verification scope

All protocol/service/widget cases use synthetic product tokens, mocked HTTP, temporary SQLite and mocked storage. No real provider, signed-in user UI or private media was accessed. Existing dependencies were reused; no download, native build or signing was performed.

Coverage includes strict route/headers/body, missing and malformed grants/responses, redirects/status failures, byte and time limits, source identity/project/token/session mismatch, original lease expiry, backward-clock behavior, local account/shop binding races, authentication invalidation, no token renewal, successful canonical names, failure/offline/background clearing, queued late results, display expiry, existing activation, offline sales, local staff continuity and both languages. Exact test results accompany the review artifact. Full-app checks are separate from deployed acceptance.
