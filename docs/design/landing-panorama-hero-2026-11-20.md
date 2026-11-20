# Cave Restaurants panoramic cashier hero

The bilingual landing uses one wide, 1817×866 WebP per locale. The built-in
image generation tool produced the restaurant scene. The original localized
Dark floor-plan capture was projected into the four measured terminal corners
during composition and exported with the photograph. This keeps the floor plan
from the app, with its sample data, inside a single published image.

- English hero is `website/assets/hero-cashier-panorama-en-20261120.webp`.
- Arabic hero is `website/assets/hero-cashier-panorama-ar-20261120.webp`.
- Both link to the original `website/assets/floor-plan-service-*-20261120.png`
  for a full-sized view.

## Cache fix

The old and current releases referenced the same one-hour-cached
`assets/styles.css`. The earlier stylesheet drew a restaurant background and
laid out the screenshot as a normal block. With the later markup, that could
show the old background, new photo, and detached app screenshot together.
The single image is loaded with a new stylesheet URL. The root HTML now
revalidates, and the previous stylesheet and image assets are available to
cached pages through their original URLs.

## Review

Chrome checked the live landing in both languages at desktop and phone widths
and reproduced the stack by loading the older stylesheet with the current
markup. The revised pages passed 12 viewport and language combinations,
with one hero image and links to the full-size app screenshots. The local
Firebase Hosting emulator verified revalidation for `/`, `/index.html` and
`/ar.html`. The static checker also requires the single-image structure,
versioned stylesheet, and localized social previews.

## Generation prompt

```text
Use case: product-mockup. Asset type: ultra-wide landing-page hero photograph for a restaurant cashier system. Photorealistic cinematic wide shot from the cashier's own standing viewpoint behind a long oak service counter, looking past a single front-facing point-of-sale terminal into a real, deep contemporary restaurant dining room. Make the restaurant the dominant subject. Several rows of individual set tables, chairs, warm pendant lighting, receding sightlines, tall windows on one side, neat subtle teal accents and rich tactile oak are clearly visible to both sides and behind the terminal. The compact graphite touchscreen sits directly in front in the lower center of the photograph, a short physical stand on the cashier counter. It faces the camera nearly square-on, with four straight distinct active-display edges, no occlusion and only slight natural perspective. The blank uniformly dark display will receive a real app screenshot later. Target an inner screen aspect ratio of about 4:3, screen roughly 37 to 41 percent of the image width so the room remains recognizable even at small sizes. Frame it around the center horizontally with the screen around the middle vertically, all of the stand visible, a narrow strip of counter at the bottom and enough headroom to show the room depth. Compose for an ultra-wide 2.1:1 center crop, with key subjects in the middle 72 percent of the image height if the generated canvas is taller. Natural midday bounce light and warm ambient lamps, premium interior photography, accurate physical scale, no fake UI or glow. No people, hands, logo, lettering, extra devices, watermarks, graphics, text, reflections that obscure the display, or duplicated screens.
```
