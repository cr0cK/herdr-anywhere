import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('protocol and models remain pure Dart without Flutter UI imports', () {
    final dirs = [
      Directory('lib/src/protocol'),
      Directory('lib/src/models'),
    ];
    for (final dir in dirs) {
      expect(dir.existsSync(), isTrue, reason: '${dir.path} must exist');
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is File && entity.path.endsWith('.dart')) {
          final content = entity.readAsStringSync();
          expect(
            content.contains('package:flutter/'),
            isFalse,
            reason: '${entity.path} must not import package:flutter/',
          );
          expect(
            content.contains('package:material_ui/'),
            isFalse,
            reason: '${entity.path} must not import package:material_ui/',
          );
          expect(
            content.contains('dart:ui'),
            isFalse,
            reason: '${entity.path} must not import dart:ui',
          );
        }
      }
    }
  });
}
