# Shop-default catalogue pricing compatibility

This client implements `shop-default-v1`. The normative contract and coordinated rollout runbook are in Cave Shops `docs/catalog-pricing-protocol.md` (same change across Shops web/backend, Shops Mobile and Cave Restaurants).

Active numeric product/option prices and private costs inherit the shop default. Client requests omit independent currency choices after a read-only pricing-policy handshake. The server then writes product/option currency labels derived from the transactional shop base, so installed readers that otherwise default to USD/LBP can read new products without a simultaneous binary update. Numeric amounts are unchanged. Existing foreign denomination metadata remains a review guard; never convert or relabel it implicitly. Desktop retains internal SQLite `currency_code` for compatibility and historical integrity. Historical order/purchase/payment/return snapshots are unchanged. CSV has stable machine columns plus file-level denomination metadata; untagged files require confirmation.

Deploy the isolated compatible backend/callable/rules first, then the coordinated latest web release. Native sources are compatible; publishing every binary first is not required for the derived-label bridge. Existing missing-label records need a separately approved metadata-only backfill review; foreign labels require confirmed denominations and must never be relabeled automatically. Older backend policy failure stops product creation before writes. Populated-catalogue base changes are blocked. No production migration or application release was performed by this source change. Never deploy Shops main's unrelated pending POS returns implicitly.

## Verified source checkpoint — 2026-11-01

- Shops web: 206 test files, 1,242 tests passed; normal Vite build and 47 public help/static prerenders passed using synthetic client configuration (not a deployable production-config release artifact).
- Backend: 305 unit tests and all 345 Firestore/Storage demo-emulator integration tests passed. An earlier parallel run had one coupon transaction lock timeout; the clean full run at concurrency 2 passed. A disk-full interrupted run was discarded and rerun after recovery.
- Shops Mobile: analyzer clean, all 424 tests passed, release web compilation passed. Admin prices resolve the shop base while preserving raw digits when authoritative display precision is absent; purchase receiving checks raw parent/options metadata.
- Cave Restaurants: analyzer clean, 1,086 tests passed, one pre-existing help-content test skipped because it requires a sibling directory named `shops.cave.technology`. Universal macOS release build passed after disk space was restored; existing Homebrew CocoaPods was selected only through the command-local PATH. No system package/config changes or app publication.
- Synthetic browser fixtures: 32 EN/AR × light/dark × desktop/phone cases passed, including legacy-price quarantine, Quick Add foreign rows, unit accessibility and explicit untagged-CSV currency confirmation. No external requests or production writes. Literal translation audit: 239 calls, zero missing EN/AR keys or hardcoded English JSX in reviewed screens.
- Preview tool Node-only synthetic regression passed. All production migration counters remain zero. Real tenant inventory and browser captures stay outside Git.

No deployment, runtime configuration changes or production migration was performed. New clients require the compatible backend policy before product creation; source push alone does not release this behavior.

## Coordinated release readiness — 2026-11-02

The backend preparation is pinned to actual deployed runtime files, retains stock/payment/loyalty/admission behavior, and excludes unrelated POS return handlers. See Shops `docs/releases/coordinated-currency-r3-2026-11-02.md`. This follow-up changes documentation only in this repository; native product/CSV/offline behavior is unchanged and its full existing suite was rerun. Production deployment, app publication, currency repairs and permission changes remain pending explicit approval.
