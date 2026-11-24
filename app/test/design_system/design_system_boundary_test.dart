import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('design_system imports only material_ui, dart libs, and local files', () {
    const allowedDartLibs = <String>{'dart:ui'};
    const allowedPackages = <String>{'package:material_ui/material_ui.dart'};

    final dir = Directory('lib/src/design_system');
    expect(dir.existsSync(), isTrue, reason: '${dir.path} must exist');
    final designSystemDirUri = dir.absolute.uri;

    final dartFiles = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .toList();
    expect(dartFiles, isNotEmpty);

    void verifyUri(File sourceFile, String uriString) {
      if (uriString.startsWith('dart:')) {
        expect(
          allowedDartLibs.contains(uriString),
          isTrue,
          reason: '${sourceFile.path} uses disallowed dart import "$uriString"',
        );
        return;
      }
      if (uriString.startsWith('package:')) {
        expect(
          allowedPackages.contains(uriString),
          isTrue,
          reason:
              '${sourceFile.path} must only import material_ui, found "$uriString"',
        );
        return;
      }
      final resolved = sourceFile.absolute.uri.resolve(uriString);
      expect(
        resolved.toString().startsWith(designSystemDirUri.toString()),
        isTrue,
        reason:
            '${sourceFile.path} resolves relative URI "$uriString" outside design_system ($resolved)',
      );
    }

    for (final file in dartFiles) {
      final parsed = parseString(
        content: file.readAsStringSync(),
        path: file.path,
      );
      expect(parsed.errors, isEmpty, reason: 'Parse errors in ${file.path}');

      for (final directive in parsed.unit.directives) {
        if (directive is NamespaceDirective) {
          final primaryUri = directive.uri.stringValue;
          if (primaryUri != null) {
            verifyUri(file, primaryUri);
          }
          for (final config in directive.configurations) {
            final configUri = config.uri.stringValue;
            if (configUri != null) {
              verifyUri(file, configUri);
            }
          }
        } else if (directive is PartDirective) {
          final partUri = directive.uri.stringValue;
          if (partUri != null) {
            verifyUri(file, partUri);
          }
        }
      }
    }
  });
}
