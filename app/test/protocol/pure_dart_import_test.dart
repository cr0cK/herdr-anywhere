import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('protocol, models, and session import only pure-Dart Isolate-safe libraries', () {
    const allowedDartLibs = <String>{
      'dart:async',
      'dart:convert',
      'dart:math',
      'dart:typed_data',
    };
    final importRegex = RegExp(
      r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
      multiLine: true,
    );

    final dirs = [Directory('lib/src/protocol'), Directory('lib/src/models')];
    for (final dir in dirs) {
      expect(dir.existsSync(), isTrue, reason: '${dir.path} must exist');
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is File && entity.path.endsWith('.dart')) {
          final content = entity.readAsStringSync();
          for (final match in importRegex.allMatches(content)) {
            final uri = match.group(1)!;
            if (uri.startsWith('dart:')) {
              expect(
                allowedDartLibs.contains(uri),
                isTrue,
                reason: '${entity.path} uses disallowed core import "$uri"',
              );
            } else {
              expect(
                uri.startsWith('package:'),
                isFalse,
                reason: '${entity.path} must not import package URI "$uri"',
              );
            }
          }
        }
      }
    }

    final sessionDir = Directory('lib/src/session');
    expect(
      sessionDir.existsSync(),
      isTrue,
      reason: 'lib/src/session must exist',
    );
    for (final entity in sessionDir.listSync(recursive: true)) {
      if (entity is File && entity.path.endsWith('.dart')) {
        final content = entity.readAsStringSync();
        for (final match in importRegex.allMatches(content)) {
          final uri = match.group(1)!;
          if (uri.startsWith('dart:')) {
            expect(
              allowedDartLibs.contains(uri),
              isTrue,
              reason: '${entity.path} uses disallowed core import "$uri"',
            );
          } else if (uri.startsWith('package:')) {
            final allowedLocalPackage =
                uri.startsWith('package:herdr_anywhere/src/models/') ||
                uri.startsWith('package:herdr_anywhere/src/protocol/') ||
                uri.startsWith('package:herdr_anywhere/src/transport/');
            expect(
              allowedLocalPackage,
              isTrue,
              reason: '${entity.path} uses disallowed package import "$uri"',
            );
          }
        }
      }
    }
  });
}
