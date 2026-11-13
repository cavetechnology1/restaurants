import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:cave_restaurants/core/utils/image_compress.dart';

Uint8List _photo(int w, int h) {
  final rnd = Random(1);
  final image = img.Image(width: w, height: h);
  for (final p in image) {
    p
      ..r = rnd.nextInt(256)
      ..g = rnd.nextInt(256)
      ..b = rnd.nextInt(256);
  }
  return img.encodeJpg(image, quality: 95);
}

void main() {
  test('a large landscape photo shrinks to 1024 wide, keeps its aspect ratio, and gets smaller', () async {
    final input = _photo(3000, 2000);
    final out = await compressProductImage(input);
    expect(out, isNotNull);
    expect(out!.extension, '.jpg');
    final decoded = img.decodeImage(out.bytes)!;
    expect(decoded.width, 1024);
    expect(decoded.height, closeTo(683, 1));
    expect(out.bytes.length, lessThan(input.length));
  });

  test('a tall photo is limited by its height instead', () async {
    final out = await compressProductImage(_photo(1500, 3000));
    final decoded = img.decodeImage(out!.bytes)!;
    expect(decoded.height, 1024);
    expect(decoded.width, 512);
  });

  test('a small image is never upscaled', () async {
    final out = await compressProductImage(_photo(400, 300));
    final decoded = img.decodeImage(out!.bytes)!;
    expect((decoded.width, decoded.height), (400, 300));
  });

  test('a cut-out PNG with transparency stays PNG (no black background)', () async {
    final image = img.Image(width: 2000, height: 2000, numChannels: 4);
    for (final p in image) {
      p.a = p.x < 1000 ? 0 : 255;
    }
    final out = await compressProductImage(img.encodePng(image));
    expect(out!.extension, '.png');
    final decoded = img.decodeImage(out.bytes)!;
    expect(decoded.width, 1024);
    expect(decoded.getPixel(10, 10).a, 0);
  });

  test('a file that is not an image returns null so the caller keeps the original', () async {
    expect(await compressProductImage(Uint8List.fromList([1, 2, 3, 4])), isNull);
  });
}
