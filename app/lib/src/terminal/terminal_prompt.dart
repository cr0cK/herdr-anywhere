import 'dart:math' as math;

import 'ansi_parser.dart';
import 'terminal_cells.dart';

final class TerminalPrompt {
  TerminalPrompt._(List<String> context, List<String> labels)
    : text = context.join('\n'),
      labels = List.unmodifiable(labels);

  final String text;
  final List<String> labels;

  bool isVisibleIn(List<AnsiLine> lines) {
    final screen = lines.map((line) => _normalize(line.text)).join('\n');
    return '\n$screen\n'.contains('\n$text\n');
  }
}

final _leftFrame = RegExp(r'^\s*[│┃║]');
final _rightFrame = RegExp(r'[│┃║]\s*$');
// The right-pointing angle quotation mark (U+203A) is terminal text here.
const _selectorPattern = r'[❯>\u203A]\s*';
final _selector = RegExp(r'^\s*' + _selectorPattern);
final _numbered = RegExp(
  r'^\s*(?:' + _selectorPattern + r')?([1-9])\.\s+(\S.*)$',
);
final _solidRule = RegExp(r'^─{2,}$');
final _yesNo = RegExp(r'\((?:y/n|yes/no)\)|\[y/n\]', caseSensitive: false);

String _withoutFrame(String line) =>
    line.replaceFirst(_leftFrame, '').replaceFirst(_rightFrame, '');

String _normalize(String line) =>
    _withoutFrame(line).replaceFirst(_selector, '').trim();

/// The latest numbered block must begin at 1 and have no skips or repeats.
/// A later unconfirmed yes/no prompt cannot inherit an older numbered row.
TerminalPrompt? detectTerminalPrompt(List<AnsiLine> lines) {
  final scan = <({int index, String text})>[];
  for (var index = lines.length - 1; index >= 0 && scan.length < 15; index--) {
    final text = _withoutFrame(lines[index].text).trimRight();
    if (text.isNotEmpty) scan.add((index: index, text: text));
  }

  var start = -1;
  var end = -1;
  var indent = 0;
  var ambiguous = false;
  var inBlock = false;
  final labels = <String>[];
  final continuation = <String>[];
  for (final line in scan.reversed) {
    final match = _numbered.firstMatch(line.text);
    if (match != null) {
      if (!inBlock) {
        start = line.index;
        labels.clear();
        ambiguous = false;
      } else if (continuation.isNotEmpty) {
        labels.last = '${labels.last} ${continuation.join(' ')}';
      }
      inBlock = true;
      end = line.index;
      continuation.clear();
      final number = match[1]!;
      indent = line.text.indexOf('$number.');
      ambiguous |= int.parse(number) != labels.length + 1;
      labels.add('$number. ${match[2]}');
    } else if (_yesNo.hasMatch(line.text)) {
      inBlock = false;
      start = -1;
      continuation.clear();
    } else if (inBlock &&
        line.text.length - line.text.trimLeft().length > indent) {
      continuation.add(line.text.trim());
    } else {
      inBlock = false;
      continuation.clear();
    }
  }
  if (start < 0 || ambiguous) return null;

  final context = _contextStart(lines, start);
  return TerminalPrompt._([
    for (var index = context; index <= end; index++)
      _normalize(lines[index].text),
  ], labels);
}

int _contextStart(List<AnsiLine> lines, int start) {
  final limit = math.max(0, start - 40);
  final width = lines
      .skip(limit)
      .take(start - limit + 1)
      .map((line) => terminalTextWidth(line.text.trimRight()))
      .fold(0, math.max);
  int? question;
  int? afterBlank;
  for (var index = start - 1; index >= limit; index--) {
    final raw = lines[index].text;
    final text = _normalize(raw);
    if (text.startsWith('╭') ||
        text.startsWith('┌') ||
        (_solidRule.hasMatch(text) && text.length == width)) {
      return index;
    }
    if (text.endsWith('?')) question ??= index;
    if (text.isEmpty) afterBlank ??= index + 1;
  }
  return question ?? afterBlank ?? limit;
}
