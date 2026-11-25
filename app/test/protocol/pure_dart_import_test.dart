import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('protocol, models, and session (transitively) import only pure-Dart Isolate-safe libraries', () {
    const allowedDartLibs = <String>{
      'dart:async',
      'dart:convert',
      'dart:math',
      'dart:typed_data',
    };
    final directiveRegex = RegExp(
      r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
      multiLine: true,
    );

    final dirs = [Directory('lib/src/protocol'), Directory('lib/src/models')];
    for (final dir in dirs) {
      expect(dir.existsSync(), isTrue, reason: '${dir.path} must exist');
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is File && entity.path.endsWith('.dart')) {
          final content = entity.readAsStringSync();
          for (final match in directiveRegex.allMatches(content)) {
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

    // Walk the full transitive import/export graph starting from lib/src/session/.
    const allowedTransitiveDartLibs = <String>{
      ...allowedDartLibs,
      'dart:collection',
      'dart:io',
      'dart:isolate',
    };
    final sessionDir = Directory('lib/src/session');
    expect(
      sessionDir.existsSync(),
      isTrue,
      reason: 'lib/src/session must exist',
    );
    final queue = <File>[
      for (final entity in sessionDir.listSync(recursive: true))
        if (entity is File && entity.path.endsWith('.dart')) entity,
    ];
    final visited = <String>{};
    final libRoot = Directory('lib').absolute.uri;

    while (queue.isNotEmpty) {
      final file = queue.removeLast();
      final canonical = file.absolute.path;
      if (!visited.add(canonical)) continue;
      expect(
        file.existsSync(),
        isTrue,
        reason: 'Transitive import $canonical does not exist',
      );

      final isSessionFile = canonical.startsWith(
        '${libRoot.toFilePath()}src/session/',
      );
      final content = file.readAsStringSync();
      for (final match in directiveRegex.allMatches(content)) {
        final uri = match.group(1)!;
        if (uri.startsWith('dart:')) {
          final allowedSet = isSessionFile
              ? allowedDartLibs
              : allowedTransitiveDartLibs;
          expect(
            allowedSet.contains(uri),
            isTrue,
            reason: '${file.path} uses disallowed core import "$uri"',
          );
        } else if (uri.startsWith('package:')) {
          if (uri.startsWith('package:herdr_anywhere/')) {
            final rel = uri.substring('package:herdr_anywhere/'.length);
            expect(
              rel.startsWith('src/models/') ||
                  rel.startsWith('src/protocol/') ||
                  rel.startsWith('src/transport/') ||
                  rel.startsWith('src/session/'),
              isTrue,
              reason: '${file.path} imports disallowed local package "$uri"',
            );
            queue.add(File.fromUri(libRoot.resolve(rel)));
          } else {
            expect(
              isSessionFile,
              isFalse,
              reason:
                  '${file.path} in session/ must not import external package "$uri"',
            );
            expect(
              uri.startsWith('package:flutter') ||
                  uri.startsWith('package:material_ui'),
              isFalse,
              reason:
                  '${file.path} must not transitively import UI package "$uri"',
            );
          }
        } else {
          final resolved = file.absolute.uri.resolve(uri);
          final resolvedPath = resolved.toFilePath();
          final libRootPath = libRoot.toFilePath();
          expect(
            resolvedPath.startsWith('${libRootPath}src/models/') ||
                resolvedPath.startsWith('${libRootPath}src/protocol/') ||
                resolvedPath.startsWith('${libRootPath}src/transport/') ||
                resolvedPath.startsWith('${libRootPath}src/session/'),
            isTrue,
            reason:
                '${file.path} uses relative import "$uri" escaping pure-Dart layers ($resolvedPath)',
          );
          queue.add(File.fromUri(resolved));
        }
      }
    }
  });
}
