# Frozen tender currency and recipient qualification

This increment remains dormant. Automatic ingredient consumption is OFF by default and is not declared release-ready by these results. Ordinary checkout retains its prior behavior.

## Changes

The pre-tender journal optionally captures the original currency list, rates, precisions, selected currency, payment method, total and Whish recipient phone/QR bytes. Older payloads omit the new field and retain their old canonical identity. Recovery records explicit observations in the original currencies, not today's exchange rates. Cash retains existing aggregate rounding; card retains original tender units and existing base rounding; Whish retains the original rounded display offer and full base-total accounting; due remains zero collected money. This does not charge or retry a payment provider.

Original tender evidence flows through the immutable sale manifest and atomic order transaction. If the accounting base currency or precision changes, pending checkout fails closed rather than reinterpreting the sale; restoration/review of that context is still required. Current tender FX-rate changes do not rewrite the frozen offer. Recovery dialogs redact on actor/request changes and panel removal. A later/replaced QR file cannot substitute for the frozen recipient in the cashier dialog or customer display. Legacy, non-managed display behavior is unchanged.

A broad display regression exposed eleven references to a nonexistent Restaurants logo asset in startup/login/navigation/dashboard and customer display. They now use the existing tracked shared Cave logo, not invented product branding. A new host guard checks literal image references for file and asset-bundle presence.

## Verified evidence

- Nine fake-SQLite currency regressions pass: frozen rates after live changes, partial card, mixed cash/change, aggregate rounding, Whish rounding, due, conflicting snapshot rejection and legacy encoding/replay.
- Thirty actual cashier UI cases pass, including seven foreign-currency cash/card/Whish fresh/split/recovery cases. Nine cash-tender cases pass. Fourteen new/legacy recovery-panel cases pass.
- Two frozen-recipient dialog regressions and three frozen-display model/widget regressions pass. The broader display/kitchen suite passes 265 tests; the separate asset guard passes one test.
- All 25 changed Dart files analyze cleanly. The exact original 30-file affected-host suite rerun passes 226/226 tests in 38 seconds, closing the stale-fixture failure; a separate selected rerun passed 118 tests. Counts above overlap; they are not an additive total.
- The isolated packaged macOS QA app passes 67 business cases in 6m24, plus teardown (log counter 68). This covers manager controls, journal accounting, actual noncash/foreign cashier UI, OFF-mode recovery, permissions and recovery authority. It does not rerun every app test or certify physical keyboard/IME, printer or payment hardware.
- The entire 662-file source snapshot matched the build evidence. Bundle SHA256: `17dba8df94d65c0706f6cef00337a10bcfd3a5dca17055bb3231d45814719fcd`. Strict deep code-sign verification passed. The owned QA process terminated and the normal AppInfo/Podfile.lock configuration was restored. No real customer data, payment, printer output or deployment occurred.

Evidence is retained in `restaurants-native-frozen-currency-20261114-*` logs/manifests and related host logs. Prior failing display logs and the stale recovery-fixture failure remain preserved; no failed assertion was suppressed. The stale test now exercises the new explicit observation controls with its original no-recollection assertions intact.

## Remaining gates

New quote-specific SIGKILL/relaunch scenarios are not established by SQLite reopen tests or in-session UI recovery. Next bounded cases should verify a recorded foreign card and an unknown Whish intent after changing live rates/recipient settings, with exact original evidence, no duplicate order/ingredient effects and explicit resolution. Prior restart evidence for older payloads remains separate.

The local kitchen ticket foundation is not yet connected to a stable bill/line identity adapter, offline chef board, same-PC chef window or physical printer attempt journal. Payment and fulfillment must remain independent, including partial payment and paid-before-send tables. Optional Restaurants SaaS is separate planned work, with no production prices, cloud provisioning or entitlement activation in this increment. No automatic return restocking is introduced.
