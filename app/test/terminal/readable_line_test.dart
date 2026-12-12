import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/terminal/ansi_parser.dart';
import 'package:herdr_anywhere/src/terminal/readable_line.dart';

List<ReadableRow> _shape(String input, int columns) =>
    shapeReadableLine(parseAnsi(input).single, columns);

List<String> _text(List<ReadableRow> rows) =>
    rows.map((row) => row.line.text).toList();

void main() {
  test('wraps at the last fitting space and drops the break space', () {
    expect(_text(_shape('ab cd efgh', 7)), ['ab cd', 'efgh']);
    expect(_text(_shape('ab cde fgh', 6)), ['ab cde', 'fgh']);
  });

  test('skips continuation padding but keeps painted spaces', () {
    for (final columns in [4, 5]) {
      expect(_text(_shape('abcd  efgh', columns)), ['abcd', 'efgh']);
    }
    final rows = _shape('abcd  \x1b[44m \x1b[49mefgh', 4);
    expect(_text(rows), ['abcd', ' efg', 'h']);
    expect(
      rows[1].line.runs.first.style.background,
      const AnsiColor.indexed(4),
    );
  });

  test(
    'hard breaks long words without splitting a grapheme or adding text',
    () {
      expect(_text(_shape('abcdef', 2)), ['ab', 'cd', 'ef']);
      expect(_text(_shape('界😀e\u0301a', 3)), ['界', '😀e\u0301', 'a']);
      expect(_text(_shape('界a', 1)), ['界', 'a']);
    },
  );

  test('hanging indent is applied only under a third of the width', () {
    final rows = _shape('  aa bb cc dd', 7);
    expect(_text(rows), ['  aa bb', 'cc dd']);
    expect(rows.map((row) => row.indent), [0, 2]);
    for (final input in ['  aa bb cc', '   aa bb cc']) {
      expect(_shape(input, 6).map((row) => row.indent), [0, 0]);
    }
    final run = _shape(' a 界😀語', 4);
    expect(_text(run), [' a', '界', '😀', '語']);
    expect(run.map((row) => row.indent), [0, 1, 1, 1]);
  });

  test('box-and-space rule lines truncate instead of wrapping', () {
    for (final (source, cut) in [
      ('──────', '────'),
      ('╭─ ──╮', '╭─ ─'),
      ('╰────╯', '╰───'),
      ('  ╰──╯', '  ╰─'),
    ]) {
      expect(_text(_shape(source, 4)), [cut]);
    }
    expect(_text(_shape('──a───', 4)), ['──a─', '──']);
    final styled = _shape('\x1b[34m╭────╮', 4).single.line.runs.single;
    expect(styled.text, '╭───');
    expect(styled.style.foreground, const AnsiColor.indexed(4));
  });

  test(
    'overwide frames drop the closer and its default-background padding',
    () {
      for (final closer in ['│', '┃', '║']) {
        expect(_text(_shape('│ ab cdef   $closer', 8)), ['│ ab', 'cdef']);
        expect(_text(_shape('│ ab   $closer  ', 8)), ['│ ab   $closer']);
      }
      expect(_text(_shape('│ hi      │', 7)), ['│ hi']);
      final rows = _shape('│ abcde\x1b[44m \x1b[49m  │', 5);
      expect(_text(rows), ['│', 'abcde', ' ']);
      expect(
        rows.last.line.runs.single.style.background,
        const AnsiColor.indexed(4),
      );
    },
  );

  test('trims default trailing spaces and keeps drawn backgrounds', () {
    expect(_text(_shape('', 4)), ['']);
    expect(_text(_shape('    ', 2)), ['']);
    expect(_text(_shape('a    ', 2)), ['a']);
    expect(_text(_shape('a\x1b[31m ', 2)), ['a']);
    expect(_text(_shape('a\x1b[44m  \x1b[49m  ', 9)), ['a  ']);
    expect(_text(_shape('a\x1b[7m  \x1b[27m ', 9)), ['a  ']);
    final rows = _shape('ab\x1b[44m \x1b[49mcd', 3);
    expect(_text(rows), ['ab ', 'cd']);
    expect(
      rows.first.line.runs.last.style.background,
      const AnsiColor.indexed(4),
    );
    expect(_text(_shape('\x1b[44m    ', 2)), ['  ', '  ']);
  });

  test('style and link survive wrapping and style changes within clusters', () {
    const uri = 'https://example.com/pane';
    final rows = _shape('a\x1b]8;;$uri\x07e\x1b[31m\u0301x\x1b]8;;\x07y', 2);
    expect(_text(rows), ['ae\u0301', 'xy']);
    expect(rows.first.line.runs.map((run) => run.link), [null, uri, uri]);
    expect(rows.last.line.runs.map((run) => run.link), [uri, null]);
    expect(
      rows.first.line.runs.last.style.foreground,
      const AnsiColor.indexed(1),
    );
  });

  test('unavailable private-use glyphs blank before layout', () {
    final source = parseAnsi('a\uf09bb\ue0a0c').single;
    expect(_text(shapeReadableLine(source, 3)), ['a b', '\ue0a0c']);
    expect(source.text, 'a\uf09bb\ue0a0c');
    expect(_text(_shape('a\uf09bb', 3)), ['a b']);
  });

  test('blanked private-use glyphs retain their non-space cells', () {
    expect(_text(_shape('─\uf09b────', 4)), ['─ ──', '──']);
    expect(_text(_shape('a\uf09b ', 4)), ['a ']);

    final rows = _shape(' \uf09babcd', 5);
    expect(_text(rows), ['  abc', 'd']);
    expect(rows.map((row) => row.indent), [0, 1]);
  });

  test('nonpositive widths use a one-column layout', () {
    for (final columns in [0, -3]) {
      expect(_text(_shape('text', columns)), ['t', 'e', 'x', 't']);
    }
  });
}
