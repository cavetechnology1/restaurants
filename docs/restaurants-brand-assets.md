# Restaurants product artwork

The product mark is the existing serving-cloche / Cave-facets artwork, copied
unchanged from `website/assets/cave-restaurants-mark.svg` to
`assets/images/cave_restaurants_mark.svg`. Its SHA-256 is
`bd1f6900d8ca48eebc3b5ed5c64c17a148c071481296c722d64dc1c5591b8812`.
Keep its original colors and 1175:750 view-box proportions. Do not stretch, crop
or redraw it. The Cave parent mark, Powered by Cave, Company Information,
Cave Accounts provider button and retained Shops invoice artwork are separate.

The transparent product PNG is 2350×1500. The square launcher source is
1024×1024 with the unchanged mark contained within 84% of the square; iOS icons
are flattened onto white. Maskable web icons use a white background and a 66%
contain box so the whole mark remains inside the maskable safe circle. The
thermal derivative retains the artwork as grayscale with transparency; it does
not establish physical-printer acceptance. Platform PNGs retain their existing
asset-catalog names and sizes. Windows application and installer ICOs contain
16, 24, 32, 48, 64, 128 and 256 px entries.

For future maintenance, export the SVG with an ordinary SVG renderer at the
specified transparent PNG size, produce the contained square source, and use
the existing `flutter_launcher_icons` configuration in `pubspec.yaml` when an
SDK lease is available. Review all output sizes/alpha and the distinct maskable
safe-area exports; copy the product ICO to the installer path as well. Record
fresh export hashes rather than assuming a different renderer produces identical
PNG compression. The original one-off Cairo/Pillow export and byte comparison
are private qualification evidence, not a new application or maintainer dependency.

The old unused POS-only raster was removed. Merchant-provided logos still take
precedence on customer displays and receipts. These source assets do not claim
an app build, signed release, installation or platform runtime acceptance.
