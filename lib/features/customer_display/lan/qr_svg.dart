import 'package:qr/qr.dart';

/// A QR code as a small SVG string (one path), for the tablet page.
String qrSvg(String data, {int quietZone = 2}) {
  final code = QrCode.fromData(
    data: data,
    errorCorrectLevel: QrErrorCorrectLevel.M,
  );
  final image = QrImage(code);
  final n = code.moduleCount;
  final size = n + quietZone * 2;
  final path = StringBuffer();
  for (var r = 0; r < n; r++) {
    var c = 0;
    while (c < n) {
      if (image.isDark(r, c)) {
        var end = c;
        while (end + 1 < n && image.isDark(r, end + 1)) {
          end++;
        }
        path.write('M${c + quietZone} ${r + quietZone}h${end - c + 1}v1h-${end - c + 1}z');
        c = end + 1;
      } else {
        c++;
      }
    }
  }
  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $size $size" '
      'shape-rendering="crispEdges"><rect width="$size" height="$size" fill="#fff"/>'
      '<path d="$path" fill="#000"/></svg>';
}
