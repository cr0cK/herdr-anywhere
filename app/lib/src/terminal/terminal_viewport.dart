import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent, SelectedContent;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../design_system/herdr_ansi_palette.dart';
import '../design_system/herdr_terminal.dart';
import '../design_system/herdr_theme.dart';
import 'ansi_parser.dart' as ansi;
import 'readable_line.dart';
import 'terminal_cells.dart';
import 'terminal_gestures.dart';
import 'terminal_output.dart';

const terminalHistoryLimitLabel = 'EARLIER OUTPUT NOT LOADED';

Future<void> _openLink(String link) async {
  final uri = Uri.tryParse(link);
  if (uri == null ||
      uri.host.isEmpty ||
      (uri.scheme != 'http' && uri.scheme != 'https')) {
    return;
  }
  try {
    // The launcher may decline to open a link. Leave the output as it is.
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on PlatformException {
    return;
  } on MissingPluginException {
    return;
  }
}

class TerminalViewport extends StatefulWidget {
  const TerminalViewport({
    super.key,
    required this.document,
    required this.mode,
    required this.textSize,
    required this.onFontSizeChanged,
    required this.onSelectionChanged,
    required this.onHistoryTop,
    this.inline = false,
    this.tailRequest = 0,
    this.onSwipePrevious,
    this.onSwipeNext,
  });

  final TerminalDocument? document;
  final TerminalMode mode;
  final double textSize;
  final ValueChanged<double> onFontSizeChanged;
  final ValueChanged<bool> onSelectionChanged;
  final VoidCallback onHistoryTop;
  final bool inline;
  final int tailRequest;
  final VoidCallback? onSwipePrevious;
  final VoidCallback? onSwipeNext;

  @override
  State<TerminalViewport> createState() => _TerminalViewportState();
}

class _TerminalViewportState extends State<TerminalViewport> {
  final _vertical = ScrollController(keepScrollOffset: false);
  final _horizontal = ScrollController(keepScrollOffset: false);
  final _selection = _TerminalSelection();
  final _selectionKey = GlobalKey<SelectionAreaState>();
  final _rowsKey = GlobalKey();
  _TerminalLayout? _layout;
  _CellMetrics? _metrics;
  double? _liveSize;
  _Anchor? _pinchAnchor;
  _Anchor? _nextAnchor;
  double _pinchY = 0;
  double _extent = 0;
  bool _scrollLocked = false;
  bool _scrolledUp = false;
  bool _newOutput = false;
  bool _userScrolling = false;
  bool _restorePending = false;
  bool _reset = false;

  bool get _readable => widget.document?.mode == TerminalMode.readable;

  @override
  void didUpdateWidget(TerminalViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.mode != oldWidget.mode) {
      _selectionKey.currentState?.selectableRegion.clearSelection();
    }
    if (widget.tailRequest != oldWidget.tailRequest) {
      _nextAnchor = null;
      _scrolledUp = false;
      _newOutput = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _vertical.hasClients) _vertical.jumpTo(0);
      });
    }
    if (widget.inline != oldWidget.inline ||
        widget.document?.mode != oldWidget.document?.mode) {
      _reset = true;
      _nextAnchor = null;
      _scrolledUp = false;
      _newOutput = false;
    } else if (_scrolledUp &&
        widget.document != null &&
        oldWidget.document != null &&
        !identical(widget.document!.lines, oldWidget.document!.lines) &&
        widget.document!.revision > oldWidget.document!.revision) {
      _newOutput = true;
    }
  }

  _Anchor? _anchorAt(double y) {
    final layout = _layout;
    if (layout == null || layout.rows.isEmpty || !_vertical.hasClients) {
      return null;
    }
    final position = _vertical.position;
    if (!position.hasContentDimensions) return null;
    final rowOffset =
        ((position.maxScrollExtent -
                    position.pixels +
                    y -
                    HerdrSpacing.space8) /
                _extent)
            .clamp(0.0, layout.rows.length - 1.0);
    final row = layout.rows[rowOffset.floor()];
    return _Anchor(row.lineIndex, row.segment.start, rowOffset % 1);
  }

  void _pinch(double scale, Offset start, Offset current) {
    if (_liveSize == null) {
      _pinchAnchor = _anchorAt(start.dy);
    }
    setState(() {
      _pinchY = current.dy;
      _liveSize = (widget.textSize * scale).clamp(11.0, 15.0);
    });
  }

  void _finishPinch() {
    final size = _liveSize;
    if (size == null) return;
    widget.onFontSizeChanged(size);
    setState(() {
      _liveSize = null;
      _nextAnchor = _pinchAnchor;
      _pinchAnchor = null;
    });
  }

  void _lockScroll(bool locked) {
    if (locked) _selectionKey.currentState?.selectableRegion.clearSelection();
    setState(() => _scrollLocked = locked);
    if (!locked) return;
    _userScrolling = false;
    // End the existing drag or fling as soon as the second finger lands.
    for (final controller in [_vertical, _horizontal]) {
      if (controller.hasClients) controller.jumpTo(controller.offset);
    }
  }

  bool _scrollNotice(ScrollNotification notice) {
    if (notice.metrics.axis != Axis.vertical || _restorePending) return false;
    if (notice is ScrollStartNotification && notice.dragDetails != null) {
      _userScrolling = true;
    }
    if (notice is ScrollUpdateNotification ||
        notice is OverscrollNotification) {
      _updateTail();
      if (_userScrolling &&
          !_scrollLocked &&
          notice.metrics.pixels >= notice.metrics.maxScrollExtent) {
        widget.onHistoryTop();
      }
    }
    if (notice is ScrollEndNotification) _userScrolling = false;
    return false;
  }

  void _updateTail() {
    final up = _readable && _vertical.hasClients && _vertical.offset > 0.5;
    if (up == _scrolledUp) return;
    // Scroll notifications arrive during layout. Rebuild the floating control
    // in the following frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_vertical.hasClients) return;
      final up = _readable && _vertical.offset > 0.5;
      if (up == _scrolledUp) return;
      setState(() {
        _scrolledUp = up;
        if (!up) _newOutput = false;
      });
    });
  }

  void _goToTail() {
    unawaited(
      _vertical.animateTo(
        0,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      ),
    );
  }

  void _pan(DragUpdateDetails details) {
    if (_scrollLocked) return;
    _moveScroll(_horizontal, -details.delta.dx);
    _moveScroll(_vertical, details.delta.dy);
  }

  void _moveScroll(ScrollController controller, double delta) {
    if (!controller.hasClients || delta == 0) return;
    final position = controller.position;
    final next = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next != position.pixels) controller.jumpTo(next);
  }

  void _restoreOffset(_TerminalLayout layout, _Anchor? anchor, double y) {
    final oldPixels = _vertical.hasClients ? _vertical.offset : 0.0;
    _restorePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(layout, _layout)) return;
      _restorePending = false;
      if (!_vertical.hasClients) return;
      final position = _vertical.position;
      final double target;
      if (_reset) {
        target = 0;
        if (_horizontal.hasClients) _horizontal.jumpTo(0);
        _reset = false;
      } else if (anchor != null) {
        final row = layout.rowFor(anchor);
        target = anchor.line < 0
            ? position.maxScrollExtent
            : position.maxScrollExtent -
                  ((row + anchor.fraction) * _extent + HerdrSpacing.space8 - y);
      } else {
        target = oldPixels;
      }
      final clamped = target.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((position.pixels - clamped).abs() > 0.01) _vertical.jumpTo(clamped);
      _updateTail();
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final size = _liveSize ?? widget.textSize;
    final style = tokens.terminalCells(size);
    final metrics = _metrics?.style == style
        ? _metrics!
        : (_metrics = _CellMetrics(style));
    final document = widget.document;

    Widget body = ColoredBox(
      color: HerdrAnsiPalette.bg,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final old = _layout;
          final columns = math.max(
            1,
            ((constraints.maxWidth - 2 * HerdrSpacing.space10) /
                    metrics.cellWidth)
                .floor(),
          );
          final extent = size * terminalLineHeight;
          final changed = old == null || !old.matches(document, columns);
          final pinchAnchor = _pinchAnchor ?? _nextAnchor;
          final anchor =
              pinchAnchor ?? (_scrolledUp && changed ? _anchorAt(0) : null);
          final layout = changed ? _TerminalLayout(document, columns) : old;
          var mapped = anchor;
          if (changed &&
              anchor != null &&
              old != null &&
              !identical(old.lines, layout.lines)) {
            final line = alignTerminalAnchor(
              old.text,
              layout.text,
              anchor.line,
            );
            mapped = line == null
                ? null
                : _Anchor(line, anchor.sourceOffset, anchor.fraction);
          }
          if (layout.marker &&
              _vertical.hasClients &&
              _vertical.position.hasContentDimensions &&
              (_vertical.offset - _vertical.position.maxScrollExtent).abs() <
                  0.5 &&
              mapped?.line == 0) {
            mapped = const _Anchor(-1, 0, 0);
          }
          final needsRestore =
              _reset || changed || _extent != extent || pinchAnchor != null;
          _layout = layout;
          _extent = extent;
          _nextAnchor = null;
          _selection.layout = layout;
          if (!widget.inline && needsRestore) {
            _restoreOffset(layout, mapped, pinchAnchor == null ? 0 : _pinchY);
          }

          final raw = document?.mode == TerminalMode.raw;
          final gridWidth = math.max(
            constraints.maxWidth,
            layout.gridColumns * metrics.cellWidth + 2 * HerdrSpacing.space10,
          );
          final inlineCount = widget.inline
              ? math.min(
                  layout.rows.length,
                  math.max(
                    0,
                    ((constraints.maxHeight - 2 * HerdrSpacing.space8) / extent)
                        .floor(),
                  ),
                )
              : layout.rows.length;
          const padding = EdgeInsets.symmetric(
            horizontal: HerdrSpacing.space10,
            vertical: HerdrSpacing.space8,
          );
          Widget buildRow(int index) {
            final row = layout.rows[index];
            return AnsiLine._(
              key: ValueKey((row.lineIndex, row.segment.start)),
              row: row,
              metrics: metrics,
              selection: _scrollLocked ? null : _selection,
            );
          }

          final Widget rows;
          if (widget.inline) {
            rows = ClipRect(
              child: Align(
                alignment: AlignmentDirectional.bottomStart,
                heightFactor: 1,
                child: Padding(
                  padding: padding,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (
                        int i = layout.rows.length - inlineCount;
                        i < layout.rows.length;
                        i++
                      )
                        SizedBox(height: extent, child: buildRow(i)),
                    ],
                  ),
                ),
              ),
            );
          } else {
            Widget list = NotificationListener<ScrollNotification>(
              onNotification: _scrollNotice,
              child: ListView.builder(
                primary: false,
                controller: _vertical,
                reverse: true,
                physics: raw ? const NeverScrollableScrollPhysics() : null,
                itemExtent: extent,
                padding: padding,
                scrollCacheExtent: ScrollCacheExtent.pixels(extent * 3),
                itemCount: layout.rows.length,
                itemBuilder: (_, index) =>
                    buildRow(layout.rows.length - index - 1),
              ),
            );
            if (raw) {
              list = GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: _pan,
                supportedDevices: const {
                  PointerDeviceKind.touch,
                  PointerDeviceKind.stylus,
                },
                child: SingleChildScrollView(
                  primary: false,
                  controller: _horizontal,
                  physics: const NeverScrollableScrollPhysics(),
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(width: gridWidth, child: list),
                ),
              );
            }
            rows = list;
          }

          final retainedRows = KeyedSubtree(key: _rowsKey, child: rows);
          final selectable = _scrollLocked
              ? retainedRows
              : DefaultSelectionStyle.merge(
                  selectionColor: HerdrAnsiPalette.selection,
                  child: SelectionArea(
                    key: _selectionKey,
                    onSelectionChanged: (content) =>
                        widget.onSelectionChanged(content != null),
                    child: SelectionContainer(
                      delegate: _selection,
                      child: retainedRows,
                    ),
                  ),
                );
          if (widget.inline) return selectable;
          return Stack(
            fit: StackFit.expand,
            children: [
              selectable,
              if (_scrolledUp)
                Positioned(
                  right: HerdrSpacing.space10,
                  bottom: HerdrSpacing.space10,
                  child: TerminalTailChip(
                    onPressed: _goToTail,
                    hasNewOutput: _newOutput,
                  ),
                ),
            ],
          );
        },
      ),
    );
    if (!widget.inline) {
      body = TerminalGestureHost(
        onSwipePrevious: widget.onSwipePrevious,
        onSwipeNext: widget.onSwipeNext,
        onPinch: _pinch,
        onPinchEnd: _finishPinch,
        onScrollLock: _lockScroll,
        child: body,
      );
    }
    return body;
  }

  @override
  void dispose() {
    _vertical.dispose();
    _horizontal.dispose();
    _selection.dispose();
    super.dispose();
  }
}

final class _Anchor {
  const _Anchor(this.line, this.sourceOffset, this.fraction);

  final int line;
  final int sourceOffset;
  final double fraction;
}

/// Aligns the old anchor on the longest matching consecutive run. For equally
/// long runs, measure the distance from the old anchor to each run.
int? alignTerminalAnchor(List<String> old, List<String> next, int anchor) {
  final matches = <String, List<int>>{};
  for (var index = 0; index < next.length; index++) {
    (matches[next[index]] ??= []).add(index);
  }
  var previous = <int, int>{};
  var best = 2;
  var distance = old.length;
  int? shift;
  for (var oldIndex = 0; oldIndex < old.length; oldIndex++) {
    final current = <int, int>{};
    for (final newIndex in matches[old[oldIndex]] ?? const <int>[]) {
      final length = (previous[newIndex - 1] ?? 0) + 1;
      current[newIndex] = length;
      final start = oldIndex - length + 1;
      final fromAnchor = math.max(
        0,
        math.max(start - anchor, anchor - oldIndex),
      );
      if (length > best ||
          (length == best && length >= 3 && fromAnchor < distance)) {
        best = length;
        distance = fromAnchor;
        shift = newIndex - oldIndex;
      }
    }
    previous = current;
  }
  return shift == null ? null : (anchor + shift).clamp(0, next.length - 1);
}

final class _TerminalRow {
  const _TerminalRow(this.lineIndex, this.segment, {this.marker = false});

  final int lineIndex;
  final ReadableRow segment;
  final bool marker;
}

final class _TerminalLayout {
  _TerminalLayout(TerminalDocument? doc, this.columns)
    : lines = doc?.lines ?? const [],
      mode = doc?.mode,
      marker = doc?.showsHistoryLimit ?? false {
    if (marker) {
      rows.add(
        _TerminalRow(
          -1,
          ReadableRow(
            ansi.AnsiLine([const ansi.AnsiRun(terminalHistoryLimitLabel)]),
          ),
          marker: true,
        ),
      );
    }
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      _starts.add(rows.length);
      final segments = mode == TerminalMode.raw
          ? [shapeRawLine(line)]
          : shapeReadableLine(line, columns);
      if (mode == TerminalMode.raw) {
        gridColumns = math.max(gridColumns, terminalTextWidth(line.text));
      }
      rows.addAll(segments.map((segment) => _TerminalRow(index, segment)));
    }
  }

  final List<ansi.AnsiLine> lines;
  final TerminalMode? mode;
  final bool marker;
  final int columns;
  final rows = <_TerminalRow>[];
  final _starts = <int>[];
  late final text = lines.map((line) => line.text).toList(growable: false);
  int gridColumns = 0;

  bool matches(TerminalDocument? doc, int newColumns) =>
      (identical(lines, doc?.lines) || (doc == null && lines.isEmpty)) &&
      marker == (doc?.showsHistoryLimit ?? false) &&
      mode == doc?.mode &&
      (mode == TerminalMode.raw || columns == newColumns);

  int rowFor(_Anchor anchor) {
    if (anchor.line < 0 || _starts.isEmpty) return 0;
    final line = math.min(anchor.line, _starts.length - 1);
    var row = _starts[line];
    final end = line + 1 < _starts.length ? _starts[line + 1] : rows.length;
    while (row + 1 < end &&
        rows[row + 1].segment.start <= anchor.sourceOffset) {
      row++;
    }
    return row;
  }
}

class AnsiLine extends StatefulWidget {
  const AnsiLine._({
    super.key,
    required this._row,
    required this._metrics,
    required this._selection,
  });

  final _TerminalRow _row;
  final _CellMetrics _metrics;
  final _TerminalSelection? _selection;

  @override
  State<AnsiLine> createState() => _AnsiLineState();
}

class _AnsiLineState extends State<AnsiLine> {
  late final _RowSelection _delegate;
  final _links = <String, TapGestureRecognizer>{};
  List<InlineSpan>? _spans;

  @override
  void initState() {
    super.initState();
    _delegate = _RowSelection(widget._row);
    if (!widget._row.marker) widget._selection?.rows.add(_delegate);
  }

  @override
  void didUpdateWidget(AnsiLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget._selection, oldWidget._selection)) {
      oldWidget._selection?.rows.remove(_delegate);
      if (!widget._row.marker) widget._selection?.rows.add(_delegate);
    }
    if (!identical(widget._row, oldWidget._row) ||
        !identical(widget._metrics, oldWidget._metrics)) {
      _delegate.row = widget._row;
      _spans = null;
    }
  }

  List<InlineSpan> _buildSpans() {
    final activeLinks = <String>{};
    final spans = <InlineSpan>[];
    final paddingOffsets = _delegate.paddingOffsets..clear();
    var position = 0;
    for (final run in widget._row.segment.line.runs) {
      final link = run.link;
      final style = _styleForRun(run);
      TapGestureRecognizer? recognizer;
      if (link != null && !run.style.has(ansi.AnsiAttribute.hidden)) {
        activeLinks.add(link);
        recognizer = _links.putIfAbsent(
          link,
          () =>
              TapGestureRecognizer()..onTap = () => unawaited(_openLink(link)),
        );
      }
      final plain = StringBuffer();
      void flush() {
        if (plain.isEmpty) return;
        spans.add(AnsiSpan(plain.toString(), style, recognizer: recognizer));
        plain.clear();
      }

      for (final grapheme in terminalGraphemes(run.text)) {
        final spacing = widget._metrics.extraSpacing(grapheme, style);
        position += grapheme.length;
        if (spacing == 0) {
          plain.write(grapheme);
        } else {
          flush();
          spans.add(AnsiSpan(grapheme, style, recognizer: recognizer));
          // Adjust only this cluster's advance. Letter spacing can affect
          // the following run when Flutter shapes adjacent spans.
          paddingOffsets.add(position++);
          spans.add(
            AnsiSpan(
              ' ',
              style,
              recognizer: recognizer,
              wordSpacing: spacing - widget._metrics.cellWidth,
              semanticsLabel: '',
            ),
          );
        }
      }
      flush();
    }
    for (final link in _links.keys.toList()) {
      if (!activeLinks.contains(link)) _links.remove(link)!.dispose();
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final style = widget._metrics.style;
    final row = widget._row;
    if (row.marker) {
      return SelectionContainer.disabled(
        child: Text(
          terminalHistoryLimitLabel,
          maxLines: 1,
          style: style.copyWith(color: HerdrAnsiPalette.muted),
          textScaler: TextScaler.noScaling,
        ),
      );
    }
    final spans = _spans ??= _buildSpans();
    return Padding(
      padding: EdgeInsets.only(
        left: row.segment.indent * widget._metrics.cellWidth,
      ),
      child: SelectionContainer(
        registrar: widget._selection,
        delegate: _delegate,
        child: Text.rich(
          TextSpan(text: spans.isEmpty ? '\u200b' : null, children: spans),
          style: style,
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.noScaling,
          softWrap: false,
          maxLines: 1,
          strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
          textWidthBasis: TextWidthBasis.longestLine,
        ),
      ),
    );
  }

  @override
  void dispose() {
    widget._selection?.rows.remove(_delegate);
    _delegate.dispose();
    for (final recognizer in _links.values) {
      recognizer.dispose();
    }
    super.dispose();
  }
}

TextStyle _styleForRun(ansi.AnsiRun run) {
  final style = run.style;
  return AnsiSpan.resolveStyle(
    fg: _resolveColor(style.foreground),
    bg: _resolveColor(style.background),
    inverse: style.has(ansi.AnsiAttribute.inverse),
    hidden: style.has(ansi.AnsiAttribute.hidden),
    linked: run.link != null,
    dim: style.has(ansi.AnsiAttribute.dim),
    underline: style.has(ansi.AnsiAttribute.underline),
    strike: style.has(ansi.AnsiAttribute.strike),
    bold: style.has(ansi.AnsiAttribute.bold),
    italic: style.has(ansi.AnsiAttribute.italic),
  );
}

Color? _resolveColor(ansi.AnsiColor? color) {
  if (color == null) return null;
  return color.isIndexed
      ? HerdrAnsiPalette.indexed(color.value)
      : HerdrAnsiPalette.trueColor(color.value);
}

final class _CellMetrics {
  _CellMetrics(this.style);

  final TextStyle style;
  late final cellWidth = _width('0', style);
  final _spacing = <(String, FontWeight?, FontStyle?), double>{};

  double extraSpacing(String grapheme, TextStyle runStyle) {
    if (grapheme.length == 1 && grapheme.codeUnitAt(0) < 0x7f) return 0;
    final key = (grapheme, runStyle.fontWeight, runStyle.fontStyle);
    final cached = _spacing[key];
    if (cached != null) return cached;
    final target = terminalCellWidth(grapheme) * cellWidth;
    final actual = _advance(grapheme, style.merge(runStyle));
    final difference = target - actual;
    if (_spacing.length == 512) _spacing.clear();
    return _spacing[key] = difference.abs() < 0.01 ? 0 : difference;
  }

  double _advance(String grapheme, TextStyle runStyle) {
    final painter = TextPainter(
      text: TextSpan(
        style: style,
        children: [
          TextSpan(text: grapheme, style: runStyle),
          const TextSpan(text: '|'),
        ],
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final offset = painter
        .getBoxesForSelection(
          TextSelection(
            baseOffset: grapheme.length,
            extentOffset: grapheme.length + 1,
          ),
        )
        .single
        .left;
    painter.dispose();
    return offset;
  }

  static double _width(String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }
}

final class _RowSelection extends StaticSelectionContainerDelegate {
  _RowSelection(this.row);

  _TerminalRow row;
  final paddingOffsets = <int>[];

  // The text engine counts padding glyphs in its selection offsets.
  int withoutPadding(int offset) =>
      offset - paddingOffsets.takeWhile((pad) => pad < offset).length;
}

final class _TerminalSelection extends StaticSelectionContainerDelegate {
  final rows = <_RowSelection>{};
  _TerminalLayout? layout;

  @override
  SelectedContent? getSelectedContent() {
    final logicalLines = layout?.lines;
    if (logicalLines == null) return null;
    final slices = <int, (int, int)>{};
    for (final child in rows) {
      final range = child.getSelection();
      if (range == null || range.startOffset == range.endOffset) continue;
      final row = child.row;
      final text = logicalLines[row.lineIndex].text;
      final start = _sourceOffset(
        text,
        row.segment,
        child.withoutPadding(math.min(range.startOffset, range.endOffset)),
      );
      final end = _sourceOffset(
        text,
        row.segment,
        child.withoutPadding(math.max(range.startOffset, range.endOffset)),
      );
      final previous = slices[row.lineIndex];
      slices[row.lineIndex] = previous == null
          ? (start, end)
          : (math.min(start, previous.$1), math.max(end, previous.$2));
    }
    if (slices.isEmpty) return null;
    final ordered = slices.keys.toList()..sort();
    final result = <String>[];
    for (final index in ordered) {
      final (start, end) = slices[index]!;
      final line = logicalLines[index];
      final trimmedEnd = math.min(end, terminalCopyLength(line));
      result.add(line.text.substring(math.min(start, trimmedEnd), trimmedEnd));
    }
    return SelectedContent(plainText: result.join('\n'));
  }

  // PUA replacement can change UTF-16 length while keeping cell width. Map
  // Flutter's displayed offsets back to the original grapheme boundaries.
  int _sourceOffset(String text, ReadableRow row, int target) {
    var offset = row.start;
    var display = 0;
    for (final grapheme in terminalGraphemes(
      text.substring(row.start, row.end),
    )) {
      if (display >= target) break;
      final shown = terminalCellDisplayText(grapheme);
      if (shown == grapheme && display + shown.length > target) {
        return offset + target - display;
      }
      offset += grapheme.length;
      display += shown.length;
    }
    return offset;
  }
}
