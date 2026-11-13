import 'dart:typed_data';
import 'package:image/image.dart' as image;

/// Runs in a worker isolate so preparing a photo cannot stall checkout.
Uint8List prepareCloudImage(Uint8List bytes) {
  final decoded = image.decodeImage(bytes);
  if (decoded == null) throw ArgumentError('The image could not be read.');
  final scale = 1600 / (decoded.width > decoded.height ? decoded.width : decoded.height);
  final resized = scale < 1 ? image.copyResize(decoded,
      width: (decoded.width * scale).round(), height: (decoded.height * scale).round()) : decoded;
  return Uint8List.fromList(image.encodePng(resized));
}
