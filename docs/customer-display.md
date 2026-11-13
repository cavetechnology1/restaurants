# Customer display

A second screen that faces the customer at the till. Built 2026-10-15 in three
phases, all in `lib/features/customer_display/`.

## What the customer sees

| Stage | Shown when | Content |
|---|---|---|
| Idle | nothing is being sold | logo, shop name, welcome message (English or Arabic), optional pictures playing behind it, optional QR of the shop page |
| Selling | the cart has items | the lines (picture, name, quantity x price, line total, the line's discount, a note the customer asked for), subtotal, discount, service charge, tax, a large total; the line that just changed is highlighted and scrolled into view |
| Paying | the cashier starts a payment | cash: amount due, received and change, live as the cashier types (mixed currencies too); card: the amount; Whish: the amount, the shop's QR and number; account: the amount and the customer's name |
| Thank you | the sale is saved | change, receipt number, loyalty stamps, a QR code to rate the visit (when the sale reaches the cloud); returns to idle after the configured seconds, or at once when the next item is scanned |

**Never shown:** cost price, stock, SKU, barcode, profit, staff names, internal
notes, other customers or a customer's balance. The customer's name appears only
when the shop turns "Greet the customer by name" on.

## How it works

```
PosScreen (rebuilds on every change)
  -> DisplaySnapshotBuilder  (pure: CartItem + formatted money -> DisplaySnapshot)
  -> CustomerDisplayFlow     (selling / paying / thanks; ignores rebuilds mid-payment)
  -> CustomerDisplayService  (one per app)
        -> second window   (desktop_multi_window, its own Flutter engine)
        -> tablet server   (LanDisplayServer, server-sent events)
```

* **The model is the privacy boundary.** `DisplaySnapshot` holds only strings the
  customer may see (`allowedKeys`); `test/customer_display_test.dart` fails if a
  field outside that list, or a cost/SKU/barcode value, reaches a message. The
  files the second window runs (`display_models.dart`,
  `ui/customer_display_screen.dart`, `ui/customer_display_host.dart`,
  `customer_display_window_app.dart`) may not import the database, the cloud or
  the order and product services; a test checks that too.
* **The second window** is the same executable: `main()` asks
  `WindowController.fromCurrentEngine()` and, when the window arguments say
  `customer_display`, runs only `runCustomerDisplayWindow` (no database, no login).
  It is created hidden, then placed on the chosen monitor, full screen and
  `show(inactive: true)` so it never takes the keyboard from the cashier. Native
  plugin registration for the extra engine is in
  `macos/Runner/MainFlutterWindow.swift`, `windows/runner/flutter_window.cpp` and
  `linux/runner/my_application.cc`.
* **Channels:** `cave_restaurants/customer_display/screen` (the monitor window) and
  `.../preview` (the framed preview), one handler each.
* **Monitors:** `screen_retriever` lists them. The monitor is the chosen one, or
  the first that is not the main one. A 2-second watcher closes the window when
  the monitor goes and reopens it when it returns.
* **Exit:** `DesktopWindowExit.closeWindow` shuts the display first; a second
  window left open would keep the app alive on macOS.

### Tablet or phone (Wi-Fi)

`LanDisplayServer` runs only while "Show on a tablet or phone" is on. It binds the
configured port (default 8765) on every network interface.

* A six-digit code is shown in Settings with a QR code of `http://<ip>:8765/?code=...`.
  Nothing is served before the code: `/` shows a code form, `/events` and `/img/*`
  return 401. Five wrong codes lock the address out for five minutes. A session
  is an HttpOnly, SameSite=Strict cookie; at most eight at a time. A new code ends
  every session.
* The page is one document with a nonce-based Content-Security-Policy
  (`default-src 'none'`), no outside request, and no inline handlers.
* Pictures are served by an id (a hash of the path) of a file the till itself put
  in a message; the page cannot name a path, and only jpg, png, webp and gif up to
  10 MB are served.
* QR codes for the tablet are drawn as SVG on the till (`qr_svg.dart`); the review
  link itself is not sent to the tablet.
* The server cannot reach the internet. Anyone on the same Wi-Fi who has the
  code can watch the customer screen (which shows only what a customer may see).
  Windows asks to allow the app on private networks the first time.

## Plan and data

* Feature `CUSTOMER_DISPLAY` (desktop; needs `DESKTOP_POS`), add-on
  `customer-display` ($3 a month, regular $5, in `scripts/seedAddons.cjs`), included
  in the POS, Pro and Multi-branch plans (`scripts/planCheckup.cjs`). Both scripts
  are dry runs until `--apply`.
* The shared catalog (`shops.cave.technology/functions/shared/featureCatalog.json`)
  was regenerated into `pos.cave.technology/lib/core/constants/feature_catalog.dart`
  and the mobile copy; web translations are in the locale files.

## Checks

* `flutter test test/customer_display_test.dart test/customer_display_screen_test.dart test/customer_display_lan_test.dart`
* `tool_screens/customer_display_screens_test.dart` renders every screen to PNG
  (`SCREENS_OUT=dir IMAGES=dir flutter test tool_screens/customer_display_screens_test.dart`).
* `tool_screens/lan_page_driver_test.dart` serves the tablet page for a browser check.
* Debug builds only: `CAVE_DISPLAY_DEMO=1` opens the preview window and plays a
  sample sale (`CAVE_DISPLAY_DEMO_SHOTS=tmp` saves the window's own pictures to
  the app's sandbox temp folder; `CAVE_DISPLAY_DEMO_LANG=ar` for Arabic). Verified
  on macOS: the second engine starts, plugins register, and every message arrives.
* Not yet verified on hardware: full screen on a real second monitor, hot plug,
  and everything on Windows.
