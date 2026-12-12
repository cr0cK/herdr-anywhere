import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/terminal/terminal_cells.dart';

void main() {
  test('wide and fullwidth graphemes occupy two cells', () {
    for (final grapheme in ['界', '한', 'Ａ', '𠀀', 'ー', '　']) {
      expect(terminalCellWidth(grapheme), 2, reason: grapheme);
    }
    for (final grapheme in ['a', 'é', '·', '│', '█', '⠋']) {
      expect(terminalCellWidth(grapheme), 1, reason: grapheme);
    }
  });

  test('combining and format characters add no cells', () {
    expect(terminalTextWidth(''), 0);
    expect(terminalTextWidth('\u0301\u0308'), 0);
    expect(terminalTextWidth('e\u0301\u0308'), 1);
    expect(terminalTextWidth('界\u0301'), 2);
    expect(terminalTextWidth('a\u200bb'), 2);
    expect(terminalTextWidth('क\u093f'), 1);
  });

  test('emoji presentation, flags, keycaps and ZWJ sequences count once', () {
    for (final grapheme in [
      '😀',
      '❤️',
      '🇫🇷',
      '1️⃣',
      '👨‍👩‍👧‍👦',
      '👩🏽‍💻',
    ]) {
      expect(terminalGraphemes(grapheme).length, 1, reason: grapheme);
      expect(terminalTextWidth(grapheme), 2, reason: grapheme);
    }
    expect(terminalTextWidth('❤♥\ufe0e'), 2);
    expect(terminalTextWidth('A👩🏽‍💻界'), 5);
  });

  test('bundled Powerline symbols stay visible in one cell', () {
    for (final code in [
      0xe0a0,
      0xe0a1,
      0xe0a2,
      0xe0b0,
      0xe0b1,
      0xe0b2,
      0xe0b3,
    ]) {
      final grapheme = String.fromCharCode(code);
      expect(terminalCellWidth(grapheme), 1);
      expect(terminalCellDisplayText(grapheme), grapheme);
    }
  });

  test('unsupported private use in all three planes becomes blank cells', () {
    for (final grapheme in [
      '\ue000',
      '\ue0b4',
      '\uf8ff',
      '\uf09b\u0301',
      '\u{f0000}',
      '\u{ffffd}',
      '\u{100000}',
      '\u{10fffd}',
    ]) {
      expect(terminalCellWidth(grapheme), 1);
      expect(terminalCellDisplayText(grapheme), ' ');
    }
    expect(terminalCellDisplayText('\u{10ffff}'), '\u{10ffff}');
  });
}
