import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Host source-tree regression. Dynamic/user-selected paths are intentionally
/// outside this check; every literal packaged image must exist and be bundled.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('all literal library image assets exist and are packaged', () async {
    final references = <String, Set<String>>{};
    final literal = RegExp(r'''['"](assets/images/[^'"\r\n]+)['"]''');
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      for (final match in literal.allMatches(entity.readAsStringSync())) {
        final path = match.group(1)!;
        if (path.contains(r'$')) continue;
        references.putIfAbsent(path, () => <String>{}).add(entity.path);
      }
    }
    expect(references, isNotEmpty);
    for (final reference in references.entries) {
      expect(
        File(reference.key).existsSync(),
        true,
        reason: '${reference.key} referenced by ${reference.value.join(', ')}',
      );
      final data = await rootBundle.load(reference.key);
      expect(data.lengthInBytes, greaterThan(0), reason: reference.key);
    }
  });
}
