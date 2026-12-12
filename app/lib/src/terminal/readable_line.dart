import 'ansi_parser.dart';
import 'terminal_cells.dart';

final class ReadableRow {
  const ReadableRow(this.line, {this.indent = 0, this.start = 0, this.end = 0});

  final AnsiLine line;
  final int indent;
  final int start;
  final int end;
}

/// Wraps one logical line into display rows without changing the source runs.
List<ReadableRow> shapeReadableLine(AnsiLine line, int availableColumns) {
  final columns = availableColumns < 1 ? 1 : availableColumns;
  final cells = _lineCells(line);
  var end = _trimEnd(cells, 0, cells.length);
  if (end == 0) return [ReadableRow(AnsiLine(const []))];

  final activeCells = cells.take(end);
  final width = activeCells.fold(0, (total, cell) => total + cell.width);
  if (width <= columns) return [_row(cells, 0, end)];
  if (activeCells.any((cell) => cell.isBox) &&
      activeCells.every((cell) => cell.isBox || cell.isSpace)) {
    final cut = _fittingEnd(cells, 0, end, columns);
    return [_row(cells, 0, cut)];
  }
  if (const {'│', '┃', '║'}.contains(cells[end - 1].grapheme)) {
    end = _trimEnd(cells, 0, end - 1);
  }

  var firstTextColumn = 0;
  for (final cell in cells.take(end)) {
    if (!cell.isSpace) break;
    firstTextColumn += cell.width;
  }
  final hangingIndent = firstTextColumn * 3 < columns ? firstTextColumn : 0;
  final rows = <ReadableRow>[];
  var start = 0;
  while (start < end) {
    final indent = rows.isEmpty ? 0 : hangingIndent;
    final fit = _fittingEnd(cells, start, end, columns - indent);
    var next = fit;
    var rowEnd = fit;
    if (fit == start) {
      // Even at one column, keep a wide grapheme intact and make progress.
      rowEnd = next = start + 1;
    } else if (fit < end) {
      var hasText = false;
      for (var index = start; index < fit; index++) {
        final cell = cells[index];
        if (!cell.isSpace) {
          hasText = true;
        } else if (hasText) {
          next = index + 1;
          rowEnd = cell.isPadding ? index : next;
        }
      }
      if (hasText && cells[fit].isPadding) {
        // A word that fills the row can break on an undrawn separator.
        rowEnd = fit;
        next = fit + 1;
      }
    }
    rows.add(_row(cells, start, rowEnd, indent: indent));
    while (next < end && cells[next].isPadding) {
      next++;
    }
    start = next;
  }
  return rows;
}

int _fittingEnd(List<_Cell> cells, int start, int end, int columns) {
  var offset = start;
  var remaining = columns;
  while (offset < end && cells[offset].width <= remaining) {
    remaining -= cells[offset].width;
    offset++;
  }
  return offset;
}

int _trimEnd(List<_Cell> cells, int start, int end) {
  while (end > start && cells[end - 1].isPadding) {
    end--;
  }
  return end;
}

ReadableRow shapeRawLine(AnsiLine line) {
  final cells = _lineCells(line);
  return _row(cells, 0, cells.length, trim: false);
}

int terminalCopyLength(AnsiLine line) {
  final cells = _lineCells(line);
  final end = _trimEnd(cells, 0, cells.length);
  return end == 0 ? 0 : cells[end - 1].end;
}

ReadableRow _row(
  List<_Cell> cells,
  int start,
  int end, {
  int indent = 0,
  bool trim = true,
}) {
  final runs = <AnsiRun>[];
  final text = StringBuffer();
  var style = const AnsiStyle();
  String? link;
  void add(String piece, AnsiRun source) {
    if (source.style != style || source.link != link) {
      if (text.isNotEmpty) {
        runs.add(AnsiRun(text.toString(), style: style, link: link));
        text.clear();
      }
      style = source.style;
      link = source.link;
    }
    text.write(piece);
  }

  final trimmedEnd = trim ? _trimEnd(cells, start, end) : end;
  for (var index = start; index < trimmedEnd; index++) {
    final cell = cells[index];
    final pieces = cell.pieces;
    if (pieces == null) {
      add(cell.text, cell.source);
    } else {
      for (final piece in pieces) {
        add(piece.text, piece);
      }
    }
  }
  if (text.isNotEmpty) {
    runs.add(AnsiRun(text.toString(), style: style, link: link));
  }
  final sourceStart = start < cells.length ? cells[start].start : 0;
  return ReadableRow(
    AnsiLine(runs),
    indent: indent,
    start: sourceStart,
    end: trimmedEnd > start ? cells[trimmedEnd - 1].end : sourceStart,
  );
}

List<_Cell> _lineCells(AnsiLine line) {
  final cells = <_Cell>[];
  final runs = line.runs;
  var index = 0;
  var offset = 0;
  var sourceOffset = 0;
  for (final grapheme in terminalGraphemes(line.text)) {
    final start = sourceOffset;
    sourceOffset += grapheme.length;
    while (offset == runs[index].text.length) {
      index++;
      offset = 0;
    }
    final source = runs[index];
    final display = terminalCellDisplayText(grapheme);
    final width = terminalCellWidth(grapheme);
    final available = source.text.length - offset;
    if (available >= grapheme.length) {
      cells.add(_Cell(grapheme, display, width, source, start));
      offset += grapheme.length;
      continue;
    }

    // SGR and OSC can occur inside an extended grapheme cluster.
    final pieces = <AnsiRun>[];
    var remaining = grapheme.length;
    while (remaining > 0) {
      final run = runs[index];
      final available = run.text.length - offset;
      final length = remaining < available ? remaining : available;
      if (length > 0) {
        pieces.add(
          AnsiRun(
            run.text.substring(offset, offset + length),
            style: run.style,
            link: run.link,
          ),
        );
      }
      offset += length;
      remaining -= length;
      if (remaining > 0) {
        index++;
        offset = 0;
      }
    }
    cells.add(
      _Cell(
        grapheme,
        display,
        width,
        source,
        start,
        pieces: display == grapheme ? pieces : null,
      ),
    );
  }
  return cells;
}

final class _Cell {
  const _Cell(
    this.grapheme,
    this.text,
    this.width,
    this.source,
    this.start, {
    this.pieces,
  });

  final String grapheme;
  final String text;
  final int width;
  final AnsiRun source;
  final int start;
  int get end => start + grapheme.length;
  final List<AnsiRun>? pieces;

  bool get isSpace => grapheme == ' ';
  bool get isPadding => isSpace && source.style.hasDefaultBackground;
  bool get isBox =>
      grapheme.length == 1 &&
      grapheme.codeUnitAt(0) >= 0x2500 &&
      grapheme.codeUnitAt(0) <= 0x257f;
}
