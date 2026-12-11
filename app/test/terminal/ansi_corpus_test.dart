import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/terminal/ansi_parser.dart';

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

  test('3,000-line fixture has a median parse time below 150 ms', () {
    final input = File('test/terminal/fixtures/$_largeFixture')
        .readAsStringSync();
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
    expect(medianMs, lessThan(150));
  });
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
