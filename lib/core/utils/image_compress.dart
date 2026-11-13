import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// A product photo ready to store: re-encoded bytes plus the file
/// extension that matches them.
typedef CompressedImage = ({Uint8List bytes, String extension});

/// Same rules as the web's compressImage (src/core/utils/imageCompression
/// .jsx), so a product photo looks and weighs the same whichever app added
/// it: longest side at most [maxSide] px, JPEG at 80% quality, except
/// images with transparency, which stay PNG so a cut-out product photo
/// doesn't gain a black background. Never upscales. Runs in a background
/// isolate so decoding a 12 MP phone photo doesn't freeze the form.
/// Returns null if the file isn't an image the decoder understands; the
/// caller then keeps the original file.
Future<CompressedImage?> compressProductImage(
  Uint8List input, {
  int maxSide = 1024,
  int quality = 80,
}) {
  return Isolate.run(() => _compress(input, maxSide, quality));
}

CompressedImage? _compress(Uint8List input, int maxSide, int quality) {
  img.Image? decoded;
  try {
    decoded = img.decodeImage(input);
  } catch (_) {
    // Corrupt or unsupported file - the decoder throws rather than
    // returning null for some inputs.
    return null;
  }
  if (decoded == null) return null;
  final oriented = img.bakeOrientation(decoded);

  var resized = oriented;
  final longest =
      oriented.width > oriented.height ? oriented.width : oriented.height;
  if (longest > maxSide) {
    resized =
        oriented.width >= oriented.height
            ? img.copyResize(
              oriented,
              width: maxSide,
              interpolation: img.Interpolation.average,
            )
            : img.copyResize(
              oriented,
              height: maxSide,
              interpolation: img.Interpolation.average,
            );
  }

  if (resized.hasAlpha && _usesTransparency(resized)) {
    return (bytes: img.encodePng(resized, level: 6), extension: '.png');
  }
  return (
    bytes: img.encodeJpg(resized, quality: quality),
    extension: '.jpg',
  );
}

bool _usesTransparency(img.Image image) {
  for (final pixel in image) {
    if (pixel.a < pixel.maxChannelValue) return true;
  }
  return false;
}
