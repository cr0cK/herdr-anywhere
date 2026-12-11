// Flutter already supplies this Dart-only package in the app's lockfile.
// ignore: depend_on_referenced_packages
import 'package:characters/characters.dart';

import 'east_asian_width.dart';

/// Extended grapheme clusters, including clusters that span multiple runs.
Iterable<String> terminalGraphemes(String text) => text.characters;

final _zeroWidth = RegExp(r'[\p{M}\p{Cf}]', unicode: true);
// The Dart runtime supports these Unicode properties, which its lint does not
// recognize. The width tests exercise both expressions.
// ignore: valid_regexps
final _emojiPresentation = RegExp(r'\p{Emoji_Presentation}', unicode: true);
final _emojiSequence = RegExp(
  // ignore: valid_regexps
  r'\p{Emoji}\uFE0F|[#*0-9]\uFE0F?\u20E3|'
  r'\p{Extended_Pictographic}\p{Grapheme_Extend}*\u200D\p{Extended_Pictographic}',
  unicode: true,
);

/// Width of one extended grapheme cluster in terminal cells.
int terminalCellWidth(String cluster) {
  if (cluster.isEmpty) return 0;
  if (cluster.length == 1 && cluster.codeUnitAt(0) < 0x7f) {
    return cluster.codeUnitAt(0) < 0x20 ? 0 : 1;
  }
  if (_emojiSequence.hasMatch(cluster)) return 2;

  var width = 0;
  final scalars = cluster.runes.iterator;
  var hasScalar = scalars.moveNext();
  while (hasScalar) {
    final code = scalars.current;
    hasScalar = scalars.moveNext();
    if (code < 0x20 || (code >= 0x7f && code <= 0x9f)) continue;
    final scalar = String.fromCharCode(code);
    if (_zeroWidth.hasMatch(scalar)) continue;
    final textPresentation = hasScalar && scalars.current == 0xfe0e;
    if (isEastAsianWide(code) ||
        (!textPresentation && _emojiPresentation.hasMatch(scalar))) {
      return 2;
    }
    width = 1;
  }
  return width;
}

int terminalTextWidth(String text) {
  var width = 0;
  for (final cluster in terminalGraphemes(text)) {
    width += terminalCellWidth(cluster);
  }
  return width;
}

/// Text to lay out for a cell cluster. Keep the original in the logical line.
String terminalCellDisplayText(String cluster) {
  if (cluster.isEmpty || cluster.codeUnitAt(0) < 0xd800) return cluster;
  final code = cluster.runes.first;
  final privateUse =
      (code >= 0xe000 && code <= 0xf8ff) ||
      (code >= 0xf0000 && code <= 0xffffd) ||
      (code >= 0x100000 && code <= 0x10fffd);
  // These are the only PUA glyphs in the bundled JetBrains Mono font maps.
  final powerline =
      (code >= 0xe0a0 && code <= 0xe0a2) || (code >= 0xe0b0 && code <= 0xe0b3);
  return privateUse && !powerline ? ' ' * terminalCellWidth(cluster) : cluster;
}
