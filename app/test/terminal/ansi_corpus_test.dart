import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/terminal/ansi_parser.dart';
import 'package:herdr_anywhere/src/terminal/readable_line.dart';
import 'package:herdr_anywhere/src/terminal/terminal_cells.dart';

const _largeFixture = 'lines3000.recent_unwrapped.ansi';
final _unparsedControl = RegExp(r'[\x00-\x1f\x7f-\x9f]');

void main() {
  final fixtures =
      Directory('test/terminal/fixtures')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.ansi'))
          .toList()
        ..sort((left, right) => left.path.compareTo(right.path));

  test('the complete manifest has a snapshot for each ANSI capture', () {
    final manifest = jsonDecode(
      File('test/terminal/fixtures/manifest.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final entries = [
      ...manifest['captures']! as List<Object?>,
      ...manifest['other_fixtures']! as List<Object?>,
    ];
    final expected = entries
        .map((entry) => (entry! as Map<String, Object?>)['file']! as String)
        .where((name) => name.endsWith('.ansi'));
    expect(
      fixtures.map((file) => file.uri.pathSegments.last),
      unorderedEquals(expected),
    );
  });

  for (final fixture in fixtures) {
    final name = fixture.uri.pathSegments.last;
    test('$name matches logical runs and leaves no unparsed controls', () {
      final lines = parseAnsi(fixture.readAsStringSync());
      final snapshot = File('${fixture.path}.runs');
      for (final line in lines) {
        for (final run in line.runs) {
          expect(_unparsedControl.hasMatch(run.text), isFalse);
        }
      }

      // Each row is an array of runs. A string is a default-style, unlinked run.
      final actual = '${lines.map(_snapshotLine).join('\n')}\n';
      if (autoUpdateGoldenFiles) snapshot.writeAsStringSync(actual);
      expect(actual, snapshot.readAsStringSync(), reason: name);
    });
  }

  for (final name in [
    'known-sgr-sample.printf.ansi',
    'shell-sgr-sample.recent_unwrapped.ansi',
    'shell-sgr-sample.visible.ansi',
  ]) {
    test('$name decodes the labeled SGR attributes and colors', () {
      final lines = parseAnsi(_fixture(name).readAsStringSync());
      AnsiLine labeledLine(String label) =>
          lines.singleWhere((line) => line.text.startsWith('$label '));
      AnsiStyle styleOf(String line, String label) =>
          labeledLine(line).runs
              .singleWhere((run) => run.text.trim() == label)
              .style;

      const attributes = {
        'bold': AnsiAttribute.bold,
        'dim': AnsiAttribute.dim,
        'italic': AnsiAttribute.italic,
        'under': AnsiAttribute.underline,
        'curly': AnsiAttribute.underline,
        'dbl': AnsiAttribute.underline,
        'inverse': AnsiAttribute.inverse,
        'hidden': AnsiAttribute.hidden,
        'strike': AnsiAttribute.strike,
      };
      for (final MapEntry(key: label, value: attribute) in attributes.entries) {
        expect(AnsiAttribute.values.where(styleOf('attr:', label).has), [
          attribute,
        ], reason: label);
      }
      // Both blink modes leave visible text and carry no style.
      expect(styleOf('attr:', 'blink rapid'), const AnsiStyle());

      for (var index = 0; index < 16; index++) {
        final slot = index % 8;
        final foregroundLabel = index < 8 ? 'F$slot' : 'B$slot';
        final backgroundLabel = index < 8 ? 'b$slot' : 'B$slot';
        expect(
          styleOf('fg16:', foregroundLabel).foreground,
          AnsiColor.indexed(index),
        );
        expect(
          styleOf('bg16:', backgroundLabel).background,
          AnsiColor.indexed(index),
        );
      }
      for (final index in [16, 21, 46, 196, 208, 226, 231, 244, 255]) {
        expect(
          styleOf('c256:', 'f$index').foreground,
          AnsiColor.indexed(index),
        );
        expect(
          styleOf('c256:', 'b$index').background,
          AnsiColor.indexed(index),
        );
      }
      expect(
        styleOf('tc;:', 'TRUE-FG').foreground,
        const AnsiColor.rgb(0xff6400),
      );
      expect(
        styleOf('tc;:', 'TRUE-BG').background,
        const AnsiColor.rgb(0x0a78c8),
      );
      // Host captures normalize colon color syntax to semicolons.
      expect(
        styleOf('tc::', 'COLON-FG').foreground,
        const AnsiColor.rgb(0xff6400),
      );
      expect(
        styleOf('tc::', 'COLON-BG').background,
        const AnsiColor.rgb(0x0a78c8),
      );
      expect(
        styleOf('tc::', 'COLON-NOCS').foreground,
        const AnsiColor.rgb(0xff6400),
      );
      expect(
        styleOf('tc::', 'COLON256').foreground,
        const AnsiColor.indexed(208),
      );
    });
  }

  test('osc8-sample.ansi pairs linked text with its URI', () {
    final lines = parseAnsi(_fixture('osc8-sample.ansi').readAsStringSync());
    const wrappedUrl =
        'https://example.com/wrapped-link/a/very/long/path/'
        'that/a/terminal/would/wrap/across/rows';
    expect(
      lines
          .expand((line) => line.runs)
          .where((run) => run.link != null)
          .map((run) => (run.text, run.link)),
      [
        ('ST-terminated link', 'https://example.com/path?a=1&b=2'),
        ('BEL-terminated link with id', 'https://example.org/b'),
        ('styled bold blue link', 'https://example.net/styled'),
        (wrappedUrl, wrappedUrl),
        ('link never closed on this line', 'https://example.com/unclosed'),
        (
          "next line (link state across lines is the parser's call)",
          'https://example.com/unclosed',
        ),
      ],
    );
  });

  test('the corpus wraps within the body and keeps non-space text in order', () {
    for (final fixture in fixtures) {
      final lines = parseAnsi(fixture.readAsStringSync());
      for (final (index, line) in lines.indexed) {
        final source = _withoutTrailingPadding(line);
        final width = terminalTextWidth(source);
        for (final columns in [8, 20, 40, 60]) {
          final rows = shapeReadableLine(line, columns);
          final reason =
              '${fixture.uri.pathSegments.last}:${index + 1} at $columns columns';
          for (final row in rows) {
            expect(
              terminalTextWidth(row.line.text),
              lessThanOrEqualTo(columns - row.indent),
              reason: reason,
            );
          }

          var expected = source;
          if (width > columns) {
            if (_ruleLine.hasMatch(source)) {
              expected = source.substring(0, columns);
            } else if (_frameCloser.hasMatch(source)) {
              expected = source.substring(0, source.length - 1);
            }
          }
          final expectedDisplay = terminalGraphemes(expected)
              .map(terminalCellDisplayText)
              .join();
          expect(
            rows.map((row) => row.line.text).join().replaceAll(' ', ''),
            expectedDisplay.replaceAll(' ', ''),
            reason: reason,
          );
        }
      }
    }
  });

  final limitMs = Platform.environment.containsKey('CI') ? 150 : 50;
  test('3,000-line fixture has a median parse time below $limitMs ms', () {
    final input = _fixture(_largeFixture).readAsStringSync();
    for (var run = 0; run < 3; run++) {
      expect(parseAnsi(input), hasLength(3000));
    }
    final times = <int>[];
    for (var run = 0; run < 10; run++) {
      final watch = Stopwatch()..start();
      final lines = parseAnsi(input);
      watch.stop();
      times.add(watch.elapsedMicroseconds);
      expect(lines, hasLength(3000));
    }
    times.sort();
    final medianMs = (times[4] + times[5]) / 2000;
    stdout.writeln(
      '3,000-line ANSI parse median: ${medianMs.toStringAsFixed(2)} ms',
    );
    expect(medianMs, lessThan(limitMs));
  });
}

File _fixture(String name) => File('test/terminal/fixtures/$name');

final _ruleLine = RegExp(r'^ *[\u2500-\u257f][\u2500-\u257f ]*$');
final _frameCloser = RegExp(r'[│┃║]$');
final _trailingSpaces = RegExp(r' +$');

String _withoutTrailingPadding(AnsiLine line) {
  final runs = line.runs;
  for (var index = runs.length - 1; index >= 0; index--) {
    final run = runs[index];
    final text = run.style.hasDefaultBackground
        ? run.text.replaceFirst(_trailingSpaces, '')
        : run.text;
    if (text.isNotEmpty) {
      return runs.take(index).map((run) => run.text).join() + text;
    }
  }
  return '';
}

String _snapshotLine(AnsiLine line) =>
    jsonEncode(line.runs.map(_snapshotRun).toList());

Object _snapshotRun(AnsiRun run) {
  final style = run.style;
  if (style == const AnsiStyle() && run.link == null) return run.text;
  final attributes = AnsiAttribute.values
      .where(style.has)
      .map((attribute) => attribute.name);
  return {
    'text': run.text,
    if (attributes.isNotEmpty) 'attributes': attributes.toList(),
    if (style.foreground case final color?) 'fg': _snapshotColor(color),
    if (style.background case final color?) 'bg': _snapshotColor(color),
    'link': ?run.link,
  };
}

Object _snapshotColor(AnsiColor color) => color.isIndexed
    ? color.value
    : '#${color.value.toRadixString(16).padLeft(6, '0')}';
