import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/terminal/ansi_parser.dart';
import 'package:herdr_anywhere/src/terminal/terminal_prompt.dart';

TerminalPrompt? _detect(String text) => detectTerminalPrompt(parseAnsi(text));

void main() {
  test('detects only the numbered prompts in the blocked capture corpus', () {
    const captures = {
      'claude-blocked-choice': 4,
      'claude-blocked-choice-write': 3,
      'codex-blocked-approval': 3,
      'codex-hooks-review-choice': 3,
      'claude-trust-folder': 0,
    };
    for (final MapEntry(key: capture, value: count) in captures.entries) {
      final file = File(
        'test/terminal/fixtures/$capture.recent_unwrapped.ansi',
      );
      final text = file
          .readAsLinesSync()
          .reversed
          .take(40)
          .toList()
          .reversed
          .join('\n');
      final prompt = _detect(text);
      if (count == 0) {
        expect(prompt, isNull, reason: capture);
      } else {
        expect(prompt!.labels, hasLength(count), reason: capture);
        for (var index = 0; index < count; index++) {
          expect(prompt.labels[index], startsWith('${index + 1}. '));
        }
      }
    }
  });

  test('wraps indented choice continuations in the latest block', () {
    final prompt = _detect('''
1. Old
2. Old
new output
  1. New
     more detail
  2. Another
     last detail
unrelated output after the last choice
''')!;
    expect(prompt.labels, ['1. New more detail', '2. Another last detail']);
    expect(prompt.text, endsWith('2. Another\nlast detail'));
    expect(_detect('1. First\n2. Last\n   final line')!.labels, [
      '1. First',
      '2. Last final line',
    ]);
    expect(_detect('1. First\n3. Third'), isNull);
    expect(_detect('1. First\n1. Again'), isNull);
    expect(_detect('1. Old\n2. Old\n\nContinue (y/n)?'), isNull);
  });

  test('recognizes a full-width rule inside vertical frame borders', () {
    const framed = '''
│───────────────│
│ Run command?  │
│ ❯ 1. Yes      │
│   2. No       │
''';
    expect(
      _detect(framed)!.text,
      '───────────────\nRun command?\n1. Yes\n2. No',
    );
  });

  test('uses the frame or full rule, then question, then blank line', () {
    for (final frame in [
      '╭──────────────',
      '┌──────────────',
      '───────────────',
    ]) {
      final prompt = _detect('earlier\n$frame\n\nRun command?\n1. Yes\n2. No')!;
      expect(prompt.text, '$frame\n\nRun command?\n1. Yes\n2. No');
    }
    expect(
      _detect('earlier\nRun command?\n\n1. Yes')!.text,
      'Run command?\n\n1. Yes',
    );
    expect(
      _detect('earlier\n\nRun command\n1. Yes')!.text,
      'Run command\n1. Yes',
    );
    expect(
      _detect('╭─────\n${List.filled(40, 'output').join('\n')}\n1. Yes')!.text,
      isNot(contains('╭')),
    );
    expect(
      _detect('1. Stale\n${List.filled(15, 'output').join('\n')}'),
      isNull,
    );
  });

  test('normalizes three selectors, but compares the command and choices', () {
    const framed = '╭───────────\n│ Run task? │\n│ ❯ 1. Yes │\n│   2. No  │';
    final prompt = _detect(framed)!;
    for (final selector in ['❯', '>', '›']) {
      final moved = framed
          .replaceAll('❯ 1', '  1')
          .replaceAll('  2. No', '$selector 2. No');
      expect(_detect(moved)!.text, prompt.text);
      expect(prompt.isVisibleIn(parseAnsi(moved)), isTrue);
      expect(
        prompt.isVisibleIn(parseAnsi(moved.replaceAll('task', 'other'))),
        isFalse,
      );
    }
    expect(prompt.isVisibleIn(parseAnsi('1. Yes\n2. No')), isFalse);
  });
}
