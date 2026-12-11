import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';

void main() {
  test('terminal colors mirror the shared kit tokens', () {
    final kit = File('../docs/specs/mockups/kit.js').readAsStringSync();
    final token = RegExp(
      r"'color-ansi-(bg|fg|muted|link|sel|pal-\d+)':\s*'(#\w+)'",
    );
    final matches = token.allMatches(kit).toList();
    final expected = {
      for (final match in matches) match[1]!: _fromCss(match[2]!),
    };
    expect(matches, hasLength(21));
    expect({
      'bg': HerdrAnsiPalette.bg,
      'fg': HerdrAnsiPalette.fg,
      'muted': HerdrAnsiPalette.muted,
      'link': HerdrAnsiPalette.link,
      'sel': HerdrAnsiPalette.selection,
      for (var index = 0; index < HerdrAnsiPalette.palette.length; index++)
        'pal-$index': HerdrAnsiPalette.palette[index],
    }, expected);
  });

  test('all required indexed palette colors meet 4.5:1 on ansi-bg', () {
    final background = HerdrAnsiPalette.bg.computeLuminance();
    expect(HerdrAnsiPalette.palette, hasLength(16));
    for (var index = 0; index < 16; index++) {
      if (index == 0 || index == 8) continue;
      final foreground = HerdrAnsiPalette.indexed(index).computeLuminance();
      expect(
        (foreground + 0.05) / (background + 0.05),
        greaterThanOrEqualTo(4.5),
        reason: 'palette color $index',
      );
    }
  });

  test('indexed colors resolve to kit colors, xterm cube and grayscale', () {
    for (var index = 0; index < 16; index++) {
      expect(HerdrAnsiPalette.indexed(index), HerdrAnsiPalette.palette[index]);
    }
    const levels = [0, 95, 135, 175, 215, 255];
    var index = 16;
    for (final red in levels) {
      for (final green in levels) {
        for (final blue in levels) {
          expect(
            HerdrAnsiPalette.indexed(index++),
            Color.fromARGB(255, red, green, blue),
          );
        }
      }
    }
    for (var level = 8; level <= 238; level += 10) {
      expect(
        HerdrAnsiPalette.indexed(index++),
        Color.fromARGB(255, level, level, level),
      );
    }
    expect(index, 256);
  });

  test('truecolor is passed through as opaque RGB', () {
    expect(HerdrAnsiPalette.trueColor(0x000000), const Color(0xff000000));
    expect(HerdrAnsiPalette.trueColor(0x0102fe), const Color(0xff0102fe));
    expect(HerdrAnsiPalette.trueColor(0xffffff), const Color(0xffffffff));
  });
}

Color _fromCss(String token) {
  final hex = int.parse(token.substring(1), radix: 16);
  return Color(
    token.length == 9 ? (hex & 0xff) << 24 | hex >> 8 : 0xff000000 | hex,
  );
}
