# Cave Restaurants landing preview

Static bilingual landing, no JS build, external requests, analytics, purchase form or live activation. Uses local IBM Plex fonts under included SIL OFL licenses and the owner-approved Restaurants cloche/cave mark.

## Preview
From the repository root: `python3 -m http.server 8126 --bind 127.0.0.1 --directory website`.
Open `/index.html` and `/ar.html`. The pages work without JavaScript.

## Scope and evidence
App capability descriptions were checked against docs/restaurant-floor-plan.md, local-kitchen-tickets.md, native-kitchen-window-qa.md, local-print-queue.md and normal-ingredient-mode-qualification.md. The screenshot is an actual widget test render from the isolated fake-data preview at /tmp/restaurants-floor-redesign/floor-en-desktop.png, captured from the reviewed production widget at commit `668cd9a4f1fcb35d4f15a6930e51ac6518fbeade` with fictional data, not a deployed application. Its test/development label remains visible and its aspect ratio is preserved.

Beta is not released. Current platform qualification is macOS single-PC; physical hardware, other platforms, multi-register and live SaaS are explicitly not claimed. Automatic ingredient deduction is disclosed as not enabled for release. Payments are external records, not payment processing. No made-up pricing, downloads, testimonials or numbers.

## Publication gates
- Root confirmed Firebase project/site `cave-restaurants`. `firebase.landing.json` targets only that Hosting site and the static `website` folder, excluding validation/source notes. It does not change app, database, auth, billing or functions. Deployment remains pending review. Domain is unconfirmed; all internal links are relative.
- Restaurants logo concept is owner-approved; clean vector reconstruction is used with a tighter display viewBox, without altering its paths.
- Review current beta qualification/capabilities, pricing and intended availability. Add real download links only once artifacts have been qualified.
- Pages and robots currently disallow indexing. Remove both noindex metas and robots disallow only when public publication is approved.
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
