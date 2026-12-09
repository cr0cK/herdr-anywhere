import 'dart:io';

import 'package:flutter/foundation.dart' show LicenseRegistry;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/main.dart';

void main() {
  group('Bundled OFL fonts, assets, LicenseRegistry, and NOTICE', () {
    test('bundled static Inter & JetBrains Mono weights are <= 500 KB and NOTICE/pubspec match', () {
      final fontFiles = <String>[
        'assets/fonts/Inter-Regular.ttf',
        'assets/fonts/Inter-Medium.ttf',
        'assets/fonts/Inter-SemiBold.ttf',
        'assets/fonts/Inter-Bold.ttf',
        'assets/fonts/JetBrainsMonoNL-Regular.ttf',
        'assets/fonts/JetBrainsMonoNL-Medium.ttf',
        'assets/fonts/JetBrainsMonoNL-SemiBold.ttf',
        'assets/fonts/JetBrainsMonoNL-Bold.ttf',
        'assets/fonts/OFL-Inter.txt',
        'assets/fonts/OFL-JetBrainsMono.txt',
      ];
      for (final rel in fontFiles) {
        final f = File(rel);
        expect(f.existsSync(), isTrue, reason: '$rel must exist');
        expect(
          f.lengthSync(),
          lessThanOrEqualTo(500 * 1024),
          reason: '$rel exceeds 500 KB limit',
        );
      }

      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('assets/fonts/OFL-Inter.txt'));
      expect(pubspec, contains('assets/fonts/OFL-JetBrainsMono.txt'));

      final expectedFonts = <({String family, String asset, int weight})>[
        (family: 'Inter', asset: 'assets/fonts/Inter-Regular.ttf', weight: 400),
        (family: 'Inter', asset: 'assets/fonts/Inter-Medium.ttf', weight: 500),
        (
          family: 'Inter',
          asset: 'assets/fonts/Inter-SemiBold.ttf',
          weight: 600,
        ),
        (family: 'Inter', asset: 'assets/fonts/Inter-Bold.ttf', weight: 700),
        (
          family: 'JetBrains Mono',
          asset: 'assets/fonts/JetBrainsMonoNL-Regular.ttf',
          weight: 400,
        ),
        (
          family: 'JetBrains Mono',
          asset: 'assets/fonts/JetBrainsMonoNL-Medium.ttf',
          weight: 500,
        ),
        (
          family: 'JetBrains Mono',
          asset: 'assets/fonts/JetBrainsMonoNL-SemiBold.ttf',
          weight: 600,
        ),
        (
          family: 'JetBrains Mono',
          asset: 'assets/fonts/JetBrainsMonoNL-Bold.ttf',
          weight: 700,
        ),
      ];
      for (final entry in expectedFonts) {
        expect(
          RegExp(
            'family:\\s*${RegExp.escape(entry.family)}[\\s\\S]*?asset:\\s*${RegExp.escape(entry.asset)}\\s+weight:\\s*${entry.weight}',
          ).hasMatch(pubspec),
          isTrue,
          reason: 'Missing or mismatched pubspec font entry for $entry',
        );
      }

      final notice = File('../NOTICE').readAsStringSync();
      expect(notice, contains('Inter Font Family'));
      expect(notice, contains('JetBrains Mono Font Family'));
      expect(notice, contains('SIL Open Font License, Version 1.1'));
    });

    testWidgets(
      'OFL-*.txt assets load via rootBundle and LicenseRegistry registers Inter & JetBrains Mono',
      (tester) async {
        registerBundledFontLicenses();
        final interText = await rootBundle.loadString(
          'assets/fonts/OFL-Inter.txt',
        );
        final jbText = await rootBundle.loadString(
          'assets/fonts/OFL-JetBrainsMono.txt',
        );
        expect(interText, contains('SIL OPEN FONT LICENSE Version 1.1'));
        expect(jbText, contains('SIL OPEN FONT LICENSE Version 1.1'));

        final entries = await LicenseRegistry.licenses.toList();
        final interRegistered = entries.any(
          (e) =>
              e.packages.contains('Inter') &&
              e.paragraphs.any((p) => p.text.contains('The Inter Project')),
        );
        final jbRegistered = entries.any(
          (e) =>
              e.packages.contains('JetBrains Mono') &&
              e.paragraphs.any(
                (p) => p.text.contains('The JetBrains Mono Project'),
              ),
        );
        expect(interRegistered, isTrue);
        expect(jbRegistered, isTrue);
      },
    );
  });
}
