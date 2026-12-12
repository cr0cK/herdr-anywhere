import 'terminal_cells.dart';

enum AnsiAttribute { bold, dim, italic, underline, inverse, hidden, strike }

/// Either a palette index (0–255) or a packed 24-bit RGB color.
extension type const AnsiColor._(({bool indexed, int value}) _data) {
  const AnsiColor.indexed(int index) : this._((indexed: true, value: index));
  const AnsiColor.rgb(int rgb) : this._((indexed: false, value: rgb));

  bool get isIndexed => _data.indexed;
  int get value => _data.value;
}

final class AnsiStyle {
  const AnsiStyle() : this._(0, null, null);
  const AnsiStyle._(this._attributes, this.foreground, this.background);

  final int _attributes;
  final AnsiColor? foreground;
  final AnsiColor? background;

  bool has(AnsiAttribute attribute) =>
      _attributes & (1 << attribute.index) != 0;

  // Inverse uses the foreground as its background, including the default fg.
  bool get hasDefaultBackground =>
      background == null && !has(AnsiAttribute.inverse);

  @override
  bool operator ==(Object other) =>
      other is AnsiStyle &&
      _attributes == other._attributes &&
      foreground == other.foreground &&
      background == other.background;

  @override
  int get hashCode => Object.hash(_attributes, foreground, background);
}

final class AnsiRun {
  const AnsiRun(this.text, {this.style = const AnsiStyle(), this.link});

  final String text;
  final AnsiStyle style;

  /// The original URI of an HTTP(S) OSC 8 link, if open for this run.
  final String? link;
}

final class AnsiLine {
  AnsiLine(Iterable<AnsiRun> runs) : runs = List.unmodifiable(runs);

  final List<AnsiRun> runs;

  String get text => runs.map((run) => run.text).join();
}

/// Parses a snapshot of terminal output. The caller chooses its isolate.
List<AnsiLine> parseAnsi(String input) => _AnsiParser(input).parse();

const _escape = 0x1b;
const _lineFeed = 0x0a;
const _tab = 0x09;
const _bell = 0x07;
const _defaultStyle = AnsiStyle();

final class _AnsiParser {
  _AnsiParser(this.input)
    : _sinceTab = input.contains('\t') ? StringBuffer() : null;

  final String input;
  final _lines = <AnsiLine>[];
  final _runs = <AnsiRun>[];
  final _pending = StringBuffer();

  // Only measure columns when a tab requires it. Count the visible text across
  // style boundaries so an SGR between code points cannot split a grapheme.
  final StringBuffer? _sinceTab;
  int _columnAtLastTab = 0;

  AnsiStyle _style = _defaultStyle;
  String? _link;
  AnsiStyle _pendingStyle = _defaultStyle;
  String? _pendingLink;

  List<AnsiLine> parse() {
    var offset = 0;
    var start = 0;
    while (offset < input.length) {
      final code = input.codeUnitAt(offset);
      if (code >= 0x20 && (code < 0x7f || code > 0x9f)) {
        if (code < 0xd800 || code > 0xdfff) {
          offset++;
        } else if (code <= 0xdbff && _isInRange(offset + 1, 0xdc00, 0xdfff)) {
          offset += 2;
        } else {
          _appendText(start, offset);
          _appendVisibleText('\ufffd');
          offset++;
          start = offset;
        }
        continue;
      }

      _appendText(start, offset);
      offset = switch (code) {
        _escape => _consumeEscape(offset + 1),
        _lineFeed => _endLine(offset + 1),
        _tab => _expandTab(offset + 1),
        _ => offset + 1,
      };
      start = offset;
    }
    _appendText(start, offset);
    _endLine(offset);
    return List.unmodifiable(_lines);
  }

  void _appendText(int start, int end) {
    if (start == end) return;
    _appendVisibleText(input.substring(start, end));
  }

  void _appendVisibleText(String text) {
    _append(text);
    _sinceTab?.write(text);
  }

  void _append(String text) {
    if (_style != _pendingStyle || _link != _pendingLink) {
      _flushRun();
      _pendingStyle = _style;
      _pendingLink = _link;
    }
    _pending.write(text);
  }

  void _flushRun() {
    if (_pending.isEmpty) return;
    _runs.add(
      AnsiRun(_pending.toString(), style: _pendingStyle, link: _pendingLink),
    );
    _pending.clear();
  }

  int _endLine(int next) {
    _flushRun();
    _lines.add(AnsiLine(_runs));
    _runs.clear();
    _columnAtLastTab = 0;
    _sinceTab?.clear();
    return next;
  }

  int _expandTab(int next) {
    final sinceTab = _sinceTab!;
    final column = _columnAtLastTab + terminalTextWidth(sinceTab.toString());
    final spaces = 8 - column % 8;
    _append(' ' * spaces);
    _columnAtLastTab = column + spaces;
    sinceTab.clear();
    return next;
  }

  int _consumeEscape(int start) {
    if (start == input.length) return start;
    final code = input.codeUnitAt(start);
    switch (code) {
      case 0x5b: // [
        return _consumeCsi(start + 1);
      case 0x5d: // ]
      case 0x50: // P
      case 0x5f: // _
      case 0x5e: // ^
      case 0x58: // X
        return _consumeString(start + 1, osc: code == 0x5d);
      default:
        final end = _skipRange(start, 0x20, 0x2f);
        return _isInRange(end, 0x30, 0x7e) ? end + 1 : end;
    }
  }

  int _consumeCsi(int start) {
    final paramsEnd = _skipRange(start, 0x30, 0x3f);
    final end = _skipRange(paramsEnd, 0x20, 0x2f);
    if (!_isInRange(end, 0x40, 0x7e)) return end;
    if (end == paramsEnd && input.codeUnitAt(end) == 0x6d) {
      _applySgr(input.substring(start, end));
    }
    return end + 1;
  }

  bool _isInRange(int offset, int first, int last) {
    if (offset >= input.length) return false;
    final code = input.codeUnitAt(offset);
    return code >= first && code <= last;
  }

  int _skipRange(int offset, int first, int last) {
    while (_isInRange(offset, first, last)) {
      offset++;
    }
    return offset;
  }

  int _consumeString(int start, {required bool osc}) {
    for (var end = start; end < input.length; end++) {
      final code = input.codeUnitAt(end);
      if (code == _lineFeed) return end;
      final terminatorLength = switch (code) {
        _bell => 1,
        _escape when _isInRange(end + 1, 0x5c, 0x5c) => 2,
        _ => 0,
      };
      if (terminatorLength == 0) continue;
      if (osc && end - start >= 3 && input.startsWith('8;', start)) {
        _applyLink(input.substring(start + 2, end));
      }
      return end + terminatorLength;
    }
    return input.length;
  }

  static final _uriControlOrSpace = RegExp(r'[\x00-\x20\x7f-\x9f]');

  void _applyLink(String paramsAndUri) {
    final separator = paramsAndUri.indexOf(';');
    if (separator == -1) return;
    final text = paramsAndUri.substring(separator + 1);
    final uri = Uri.tryParse(text);
    _link =
        uri != null &&
            (uri.scheme == 'http' || uri.scheme == 'https') &&
            uri.host.isNotEmpty &&
            !_uriControlOrSpace.hasMatch(text)
        ? text
        : null;
  }

  static final _privateParameters = RegExp('[<=>?]');

  void _applySgr(String parameters) {
    if (parameters.isEmpty || parameters == '0') {
      _style = _defaultStyle;
      return;
    }
    // Private CSI parameters do not identify a standard SGR command.
    if (_privateParameters.hasMatch(parameters)) return;

    var attributes = _style._attributes;
    var foreground = _style.foreground;
    var background = _style.background;
    final fields = parameters.split(';');
    for (var index = 0; index < fields.length; index++) {
      final field = fields[index];
      final subfields = field.contains(':') ? field.split(':') : null;
      final code = field.isEmpty ? 0 : int.tryParse(subfields?.first ?? field);

      if (code == 38 || code == 48 || code == 58) {
        final AnsiColor? color;
        if (subfields != null) {
          color = _colonColor(subfields);
        } else {
          final mode = int.tryParse(fields.elementAtOrNull(index + 1) ?? '');
          color = _extendedColor(mode, fields, index + 2);
          // Skip the mode and its arguments, even for an incomplete color or
          // an underline color (58) that we do not render.
          index += switch (mode) {
            5 => 2,
            2 => 4,
            _ => 1,
          };
        }
        if (color != null) {
          if (code == 38) foreground = color;
          if (code == 48) background = color;
        }
        continue;
      }

      if (subfields != null) {
        if (code == 4 && subfields.length == 2) {
          final variant = int.tryParse(subfields[1]);
          final underline = _mask(AnsiAttribute.underline);
          if (variant == 0) attributes &= ~underline;
          if (variant != null && variant >= 1 && variant <= 5) {
            attributes |= underline;
          }
        }
        continue;
      }

      switch (code) {
        case 0:
          attributes = 0;
          foreground = null;
          background = null;
        case 1:
          attributes |= _mask(AnsiAttribute.bold);
        case 2:
          attributes |= _mask(AnsiAttribute.dim);
        case 3:
          attributes |= _mask(AnsiAttribute.italic);
        case 4 || 21: // Single or double underline.
          attributes |= _mask(AnsiAttribute.underline);
        case 7:
          attributes |= _mask(AnsiAttribute.inverse);
        case 8:
          attributes |= _mask(AnsiAttribute.hidden);
        case 9:
          attributes |= _mask(AnsiAttribute.strike);
        case 22:
          attributes &= ~(_mask(AnsiAttribute.bold) | _mask(AnsiAttribute.dim));
        case 23:
          attributes &= ~_mask(AnsiAttribute.italic);
        case 24:
          attributes &= ~_mask(AnsiAttribute.underline);
        case 27:
          attributes &= ~_mask(AnsiAttribute.inverse);
        case 28:
          attributes &= ~_mask(AnsiAttribute.hidden);
        case 29:
          attributes &= ~_mask(AnsiAttribute.strike);
        case final int n when n >= 30 && n <= 37:
          foreground = AnsiColor.indexed(n - 30);
        case final int n when n >= 40 && n <= 47:
          background = AnsiColor.indexed(n - 40);
        case final int n when n >= 90 && n <= 97:
          foreground = AnsiColor.indexed(n - 90 + 8);
        case final int n when n >= 100 && n <= 107:
          background = AnsiColor.indexed(n - 100 + 8);
        case 39:
          foreground = null;
        case 49:
          background = null;
      }
    }
    _style = AnsiStyle._(attributes, foreground, background);
  }
}

int _mask(AnsiAttribute attribute) => 1 << attribute.index;

AnsiColor? _colonColor(List<String> fields) {
  final mode = int.tryParse(fields[1]);
  if (mode == 5 && fields.length == 3 || mode == 2 && fields.length == 5) {
    return _extendedColor(mode, fields, 2);
  }
  // ISO colon form: a blank or zero color-space field means default RGB.
  if (mode == 2 &&
      fields.length == 6 &&
      (fields[2] == '' || fields[2] == '0')) {
    return _extendedColor(mode, fields, 3);
  }
  return null;
}

AnsiColor? _extendedColor(int? mode, List<String> fields, int start) {
  if (mode == 5 && fields.length > start) {
    final index = _byte(fields[start]);
    return index == null ? null : AnsiColor.indexed(index);
  }
  if (mode == 2 && fields.length >= start + 3) {
    final red = _byte(fields[start]);
    final green = _byte(fields[start + 1]);
    final blue = _byte(fields[start + 2]);
    if (red != null && green != null && blue != null) {
      return AnsiColor.rgb(red << 16 | green << 8 | blue);
    }
  }
  return null;
}

int? _byte(String field) {
  final value = int.tryParse(field);
  return value != null && value >= 0 && value <= 255 ? value : null;
}
