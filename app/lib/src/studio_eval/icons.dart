import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// The icons of `icons/` that the feed draws: the inner markup of each SVG on
/// its 24 by 24 grid, drawn with `currentColor`, stroke width 2, round caps
/// and joins.
const Map<String, String> _iconMarkup = {
  'host':
      '<rect x="3" y="4" width="18" height="7" rx="2"/><rect x="3" y="13" width="18" height="7" rx="2"/><path d="M7 7.5h.01M7 16.5h.01"/>',
  'agent':
      '<rect x="4" y="8" width="16" height="12" rx="3"/><path d="M12 8V4"/><path d="M9 13h.01M15 13h.01"/>',
  'agent-claude':
      '<path d="M12 3v18M3 12h18M5.6 5.6l12.8 12.8M18.4 5.6L5.6 18.4"/>',
  'agent-codex':
      '<path d="M12 3l8 4.5v9L12 21l-8-4.5v-9z"/><path d="M10 10l-2 2 2 2M14 10l2 2-2 2"/>',
  'agent-agy': '<path d="M12 4l8 16H4z"/><path d="M8.5 14h7"/>',
  'blocked': '<circle cx="12" cy="12" r="9"/><path d="M10 9v6M14 9v6"/>',
  'workspace':
      '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
  'refresh': '<path d="M20 12a8 8 0 1 1-2.3-5.7"/><path d="M20 4v5h-5"/>',
  'error': '<circle cx="12" cy="12" r="9"/><path d="M9 9l6 6M15 9l-6 6"/>',
  'success': '<circle cx="12" cy="12" r="9"/><path d="M8 12.5l3 3 5-6"/>',
  'ci': '<circle cx="12" cy="12" r="9"/><path d="M8 12.5l3 3 5-6"/>',
  'working': '<path d="M12 3a9 9 0 1 0 9 9"/>',
  'idle': '<path d="M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z"/>',
  'warning': '<path d="M12 3l10 18H2z"/><path d="M12 10v5M12 18v.5"/>',
  'chevron-right': '<path d="M9 5l7 7-7 7"/>',
  'chevron-down': '<path d="M5 9l7 7 7-7"/>',
  'fullscreen': '<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/>',
  'terminal': '<path d="M4 6l6 6-6 6"/><path d="M13 18h7"/>',
  'key':
      '<circle cx="8" cy="15" r="4"/><path d="M11 12l9-9"/><path d="M16 7l3 3"/>',
  'pull-request':
      '<circle cx="6" cy="5" r="2"/><circle cx="6" cy="19" r="2"/><circle cx="18" cy="19" r="2"/><path d="M6 7v10"/><path d="M18 17V9a3 3 0 0 0-3-3h-3"/><path d="M14 3l-2 3 2 3"/>',
  // The check mark of a selected segment, drawn by the reference.
  'check': '<path d="M5 12l5 5 9-10"/>',
};

final RegExp _element = RegExp(r'<(path|rect|circle)\s([^>]*)/>');
final RegExp _attribute = RegExp(r'([\w-]+)="([^"]*)"');
final RegExp _pathToken = RegExp(r'[a-zA-Z]|-?(?:\d+\.?\d*|\.\d+)(?:e-?\d+)?');

Path _parsePath(String d) {
  final tokens = _pathToken.allMatches(d).map((m) => m[0]!).toList();
  final path = Path();
  var i = 0;
  var x = 0.0, y = 0.0, startX = 0.0, startY = 0.0;
  var command = '';
  double number() => double.parse(tokens[i++]);
  bool isCommand(String t) => RegExp(r'^[a-zA-Z]$').hasMatch(t);

  while (i < tokens.length) {
    if (isCommand(tokens[i])) command = tokens[i++];
    final relative = command == command.toLowerCase();
    switch (command.toLowerCase()) {
      case 'm':
        final nx = number() + (relative ? x : 0);
        final ny = number() + (relative ? y : 0);
        path.moveTo(nx, ny);
        x = startX = nx;
        y = startY = ny;
        // Further pairs after a moveto are linetos.
        command = relative ? 'l' : 'L';
      case 'l':
        final nx = number() + (relative ? x : 0);
        final ny = number() + (relative ? y : 0);
        path.lineTo(nx, ny);
        x = nx;
        y = ny;
      case 'h':
        x = number() + (relative ? x : 0);
        path.lineTo(x, y);
      case 'v':
        y = number() + (relative ? y : 0);
        path.lineTo(x, y);
      case 'a':
        final rx = number();
        final ry = number();
        final rotation = number();
        final largeArc = number() != 0;
        final sweep = number() != 0;
        final nx = number() + (relative ? x : 0);
        final ny = number() + (relative ? y : 0);
        path.arcToPoint(
          Offset(nx, ny),
          radius: Radius.elliptical(rx, ry),
          rotation: rotation * math.pi / 180,
          largeArc: largeArc,
          clockwise: sweep,
        );
        x = nx;
        y = ny;
      case 'z':
        path.close();
        x = startX;
        y = startY;
      default:
        throw FormatException('Unsupported SVG path command $command');
    }
  }
  return path;
}

final Map<String, List<Path>> _cache = {};

List<Path> _shapes(String name) {
  return _cache.putIfAbsent(name, () {
    final markup = _iconMarkup[name];
    if (markup == null) throw ArgumentError('Unknown icon $name');
    final shapes = <Path>[];
    for (final element in _element.allMatches(markup)) {
      final attrs = {
        for (final a in _attribute.allMatches(element[2]!)) a[1]!: a[2]!,
      };
      double n(String key) => double.parse(attrs[key] ?? '0');
      switch (element[1]) {
        case 'path':
          shapes.add(_parsePath(attrs['d']!));
        case 'rect':
          final r = n('rx');
          shapes.add(
            Path()..addRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTWH(n('x'), n('y'), n('width'), n('height')),
                Radius.circular(r),
              ),
            ),
          );
        case 'circle':
          shapes.add(
            Path()..addOval(
              Rect.fromCircle(center: Offset(n('cx'), n('cy')), radius: n('r')),
            ),
          );
      }
    }
    return shapes;
  });
}

class _IconPainter extends CustomPainter {
  _IconPainter(this.name, this.color);

  final String name;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24;
    canvas.scale(scale);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    for (final shape in _shapes(name)) {
      canvas.drawPath(shape, paint);
    }
  }

  @override
  bool shouldRepaint(_IconPainter old) => old.name != name || old.color != color;
}

/// The `Icon` primitive: the SVG of `icons/`, sized by its type role or its
/// component, drawn in the current color (the ambient [IconTheme]).
class StudioIcon extends StatelessWidget {
  const StudioIcon(this.name, {super.key, this.size = StudioSize.iconMd, this.color});

  final String name;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final resolved = color ?? IconTheme.of(context).color ?? DefaultTextStyle.of(context).style.color!;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _IconPainter(name, resolved)),
    );
  }
}
