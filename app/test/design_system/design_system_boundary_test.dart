import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('design_system imports only material_ui, dart libs, and local files', () {
    const allowedDartLibs = <String>{'dart:ui'};
    const allowedPackages = <String>{'package:material_ui/material_ui.dart'};
    final importRegex = RegExp(
      r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
      multiLine: true,
    );

    final dir = Directory('lib/src/design_system');
    expect(dir.existsSync(), isTrue, reason: '${dir.path} must exist');

    final dartFiles = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .toList();
    expect(dartFiles, isNotEmpty);

    for (final file in dartFiles) {
      final content = file.readAsStringSync();
      for (final match in importRegex.allMatches(content)) {
        final uri = match.group(1)!;
        if (uri.startsWith('dart:')) {
          expect(
            allowedDartLibs.contains(uri),
            isTrue,
            reason: '${file.path} uses disallowed dart import "$uri"',
          );
        } else if (uri.startsWith('package:')) {
          expect(
            allowedPackages.contains(uri),
            isTrue,
            reason: '${file.path} must only import material_ui, found "$uri"',
          );
        } else {
          expect(
            uri.contains('transport') ||
                uri.contains('storage') ||
                uri.contains('protocol') ||
                uri.contains('models'),
            isFalse,
            reason:
                '${file.path} must not depend on app feature layers ("$uri")',
          );
        }
      }
    }
  });
}
