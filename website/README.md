# Cave Restaurants landing preview

Static bilingual landing, no JS build, external requests, analytics, purchase form or live activation. Uses local IBM Plex fonts under included SIL OFL licenses and the owner-approved Restaurants cloche/cave mark.

## Preview
From the repository root: `python3 -m http.server 8126 --bind 127.0.0.1 --directory website`.
Open `/index.html` and `/ar.html`. The pages work without JavaScript.

## Scope and evidence
App capability descriptions were checked against docs/restaurant-floor-plan.md, local-kitchen-tickets.md, native-kitchen-window-qa.md, local-print-queue.md and normal-ingredient-mode-qualification.md. The original Light screenshot is an actual widget test render from `/tmp/restaurants-floor-redesign/floor-en-desktop.png` at source `668cd9a4f1fcb35d4f15a6930e51ac6518fbeade`. It remains preserved as `assets/floor-plan-test-render.png`. The current localized Dark previews are documented below. These widget renders use fictional data, are not deployed-application or hardware evidence, retain their test/development labels and preserve their aspect ratios.

Beta is not released. Current platform qualification is macOS single-PC; physical hardware, other platforms, multi-register and live SaaS are explicitly not claimed. Automatic ingredient deduction is disclosed as not enabled for release. Payments are external records, not payment processing. No made-up pricing, downloads, testimonials or numbers.

## Publication gates
- The committed `firebase.landing.json` targets the `cave-restaurants` Hosting site and static `website` folder, excluding validation/source notes. This is configuration source, not verification of live project access or deployed behavior. It does not change app, database, auth, billing or functions. Deployment remains pending review. The intended domain is restaurants.cave.technology. The public check returned HTTP 404 on 2026-11-20. Confirm the site binding before deploying.
- Restaurants logo concept is owner-approved; clean vector reconstruction is used with a tighter display viewBox, without altering its paths.
- Review current beta qualification/capabilities, pricing and intended availability. Add real download links only once artifacts have been qualified.
- Both language pages include canonical URLs, reciprocal language links, social previews and a sitemap for the intended public host. Use a non-indexable preview host or a noindex response header for any preview. Approve and verify production Hosting separately.
- Hosting config includes CSP default-src 'self'; img-src 'self'; style-src 'self'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none', X-Content-Type-Options nosniff, and Referrer-Policy strict-origin-when-cross-origin in the selected host configuration.

## Checks
`python3 website/check.py` validates local asset/link targets, language/direction, privacy and release guardrails. It is not a visual browser test.

## Landing family refinement
The 2026-11-14 visual review of the public POS/Shops pages informed the screenshot-led hero, compact navigation, dual CTA hierarchy, feature cards and product-family footer. Restaurants uses its own actual labeled fixture render; no synthetic UI photography, old Shops sync/subscription claims, launch date or installer availability was copied.

## Approved brand and restaurant scene
`assets/cave-restaurants.svg` is the clean vector reconstruction of the owner-approved cloche/cave concept supplied by the logo task. `cave-restaurants-mark.svg` changes only its viewBox to remove empty margins for header/favicon use.

`restaurant-scene.png` was generated with built-in imagegen, not an API/CLI fallback. It is a fictional illustrative environment, disclosed in both languages. The UI is the unchanged real widget-test PNG rendered as a separate HTML image, never regenerated or perspective-distorted. The original image is independently openable. No hardware compatibility is implied.

Generation prompt: photorealistic contemporary neighborhood restaurant, warm wooden counter, deep teal wall accents, soft open kitchen and dining area, pendant lamps; darker quiet left space for copy and clean right countertop; no devices/screens, UI, words, logo, watermark or required people; professional warm amber lighting balanced with natural daylight; full-bleed 16:9 landscape.

## Presentation refresh
The owner-requested polish pass uses a quieter centered headline, a larger scene-backed interface showcase, clearer CTA hierarchy, spacious feature cards, a contrasting offline section and a lighter contact panel. Both English and Arabic retain the same content and real preview provenance. The generated restaurant setting remains separate from the original interface image. No application features or release claims were changed by this styling pass.

Browser QA covers exact 320, 390, 768 and 1440 CSS-pixel viewports in both languages, image/font loading, horizontal-overflow checks and native FAQ open/close behavior. Desktop and Arabic phone pixel previews are reviewed separately from the static checker.

## Independent offline landing refresh — 2026-11-19

The bilingual pages now explain six concrete workflows: tables, local kitchen
tickets, split-item checkout review, menu/stock, payment history and local ZIP
backups. The free offline workspace includes the owner and one employee without
online registration. Optional Cloud commercial services remain in preparation;
Accounts is the only online identity. No paid plan, public installer, networked
kitchen or automatic ingredient deduction is offered by the page.

The exact existing cloche SVG is the product mark in the header, favicon and
footer. The separate Cave symbol belongs to Powered by Cave. Neither source SVG,
fonts nor the actual earlier fixture screenshot is changed by this refresh.
Numbered decorative card badges were removed. All page copy remains useful in
English and Arabic without JavaScript.

Run `python3 -B website/check.py` for the retained static guard. The local browser
review uses its own disposable headless profile and loopback server: both
languages at 320, 390, 768 and 1440 pixels, real FAQ open/close, local resources,
fragment links, horizontal overflow and separate product/parent marks. Browser
screenshots/evidence stay in private temporary storage. Source and browser checks
do not qualify a new native binary, physical hardware, paid activation or live
hosting. Publication still requires separate owner approval.


## Current Dark floor previews — 2026-11-19

English and Arabic pages now use their own `floor-plan-dark-en-20261119.png` and
`floor-plan-dark-ar-20261119.png` captures. Both are unchanged 1920×1800 PNG outputs
from the actual production `TableFloorPlan` widget, rendered with the current
Cave Dark palette and bundled IBM Plex fonts. Each shows eight fictional tables,
three open bills, and separate kitchen-ready and staff-attention states. The
original Light asset remains in the repository. Website styling stays Light-only.

Reproduce from the repository with:

```sh
flutter test --no-pub --dart-define=RESTAURANTS_DARK_SCREENS_OUT=/tmp/restaurants-dark-screens test/restaurant_dark_theme_capture_test.dart
```

The capture harness also checks the real widget, locale direction and current
Dark page/card colors. The visible source-fixture labels and release/hardware
disclaimers remain; these images do not qualify a new native binary, live service
or released app.
