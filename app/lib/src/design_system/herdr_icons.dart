import 'package:material_ui/material_ui.dart';

import 'herdr_theme.dart';

/// Names of the one icon set (`NAV.md` §4.0 *Icons*, kit `x-herdr-icon`).
enum HerdrIconName {
  chevronLeft(Icons.chevron_left),
  chevronRight(Icons.chevron_right),
  chevronDown(Icons.expand_more),
  chevronUp(Icons.expand_less),
  openInFull(Icons.open_in_full),
  close(Icons.close),
  check(Icons.check),
  arrowUp(Icons.arrow_upward),
  arrowDown(Icons.arrow_downward),
  arrowLeft(Icons.arrow_back),
  arrowRight(Icons.arrow_forward),
  keyboardReturn(Icons.keyboard_return),
  moreVert(Icons.more_vert),
  raw(Icons.terminal),

  /// Filled label carets: only inside a text label (the triangle's base is the
  /// label's cap height).
  caretRight(Icons.arrow_right),
  caretDown(Icons.arrow_drop_down),
  caretUp(Icons.arrow_drop_up);

  const HerdrIconName(this.data);

  /// The Material glyph this name draws.
  final IconData data;

  /// Whether this is one of the filled `caret-*` label carets.
  bool get isCaret =>
      this == caretRight || this == caretDown || this == caretUp;
}

/// Icon size: `s` = `size-icon-s` (16dp, every icon), `l` = `size-icon-l`
/// (20dp, the back chevron only).
enum HerdrIconSize {
  s(HerdrSizes.iconS),
  l(HerdrSizes.iconL);

  const HerdrIconSize(this.dimension);
  final double dimension;
}

/// Colour of a [HerdrIcon]: `inherit` follows the surrounding `IconTheme`.
enum HerdrIconTone { inherit, fg, muted, accent, danger, warn, ok }

/// The one icon of the app: `Icon(Icons.x, size:)` at 16dp (`s`, default) or
/// 20dp (`l`, only inside `HerdrBackButton`). Label carets (`caret-*`) draw the
/// Material glyph at ~20.5dp clipped and centered in the 16dp box, so the
/// triangle's base (8dp) equals the label's cap height.
class HerdrIcon extends StatelessWidget {
  const HerdrIcon(
    this.name, {
    super.key,
    this.size = HerdrIconSize.s,
    this.tone = HerdrIconTone.inherit,
    this.semanticLabel,
  });

  /// Internal glyph size of a `caret-*` icon (`16 * 1.28`).
  static const double caretGlyphSize = 20.5;

  /// A `size l` glyph is drawn at `1.3x` its 20dp box (centered, unclipped):
  /// the Material `chevron_left` carries side bearing, and this makes its ink
  /// as tall as the kit's drawn back chevron (13 of 20dp).
  static const double largeGlyphScale = 1.3;

  final HerdrIconName name;
  final HerdrIconSize size;
  final HerdrIconTone tone;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final color = switch (tone) {
      HerdrIconTone.inherit => null,
      HerdrIconTone.fg => tokens.fg,
      HerdrIconTone.muted => tokens.muted,
      HerdrIconTone.accent => tokens.accent,
      HerdrIconTone.danger => tokens.danger,
      HerdrIconTone.warn => tokens.warn,
      HerdrIconTone.ok => tokens.ok,
    };
    final box = size.dimension;
    final glyph = name.isCaret
        ? HerdrIcon.caretGlyphSize
        : (size == HerdrIconSize.l ? box * HerdrIcon.largeGlyphScale : box);
    final icon = Icon(
      name.data,
      size: glyph,
      color: color,
      semanticLabel: semanticLabel,
    );
    return ExcludeSemantics(
      excluding: semanticLabel == null,
      child: SizedBox(
        width: box,
        height: box,
        child: name.isCaret || size == HerdrIconSize.l
            ? ClipRect(
                child: OverflowBox(
                  minWidth: glyph,
                  maxWidth: glyph,
                  minHeight: glyph,
                  maxHeight: glyph,
                  child: icon,
                ),
              )
            : Center(child: icon),
      ),
    );
  }
}

/// Trailing chevron of a row or bar: a `chevron-right` (direct navigation),
/// `chevron-down` (expandable) or `chevron-up` [HerdrIcon], `size-icon-s` wide,
/// `muted` (or `accent`).
class HerdrRowChevron extends StatelessWidget {
  const HerdrRowChevron({
    super.key,
    this.name = HerdrIconName.chevronRight,
    this.accent = false,
  }) : assert(
         name == HerdrIconName.chevronRight ||
             name == HerdrIconName.chevronDown ||
             name == HerdrIconName.chevronUp,
       );

  final HerdrIconName name;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return HerdrIcon(
      name,
      tone: accent ? HerdrIconTone.accent : HerdrIconTone.muted,
    );
  }
}

/// Monochrome agent family glyph rendered by [HerdrAgentIcon] (`NAV.md` §3).
enum HerdrAgentGlyph { claude, codex, agy, generic }

/// Crisp `16×16dp` (`size-icon-s`) clean-room monochrome vector glyph for detected Agents
/// (`NAV.md` §3). Zero dependency on external SVG loaders.
class HerdrAgentIcon extends StatelessWidget {
  const HerdrAgentIcon({
    super.key,
    required this.glyph,
    this.size = HerdrSizes.iconS,
    this.selected = false,
    this.color,
    this.semanticLabel,
  });

  final HerdrAgentGlyph glyph;
  final double size;
  final bool selected;
  final Color? color;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final resolvedColor = color ?? (selected ? tokens.fg : tokens.muted);
    final label =
        semanticLabel ??
        switch (glyph) {
          HerdrAgentGlyph.claude => 'claude',
          HerdrAgentGlyph.codex => 'codex',
          HerdrAgentGlyph.agy => 'agy',
          HerdrAgentGlyph.generic => 'agent',
        };

    return Semantics(
      image: true,
      label: label,
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _AgentGlyphPainter(glyph: glyph, color: resolvedColor),
        ),
      ),
    );
  }
}

class _AgentGlyphPainter extends CustomPainter {
  const _AgentGlyphPainter({required this.glyph, required this.color});

  static const double _sixtyDegreesRadians = 1.0471975511965976;

  final HerdrAgentGlyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final scaleX = size.width / 16.0;
    final scaleY = size.height / 16.0;
    canvas.save();
    canvas.scale(scaleX, scaleY);

    switch (glyph) {
      case HerdrAgentGlyph.claude:
        _paintClaude(canvas);
      case HerdrAgentGlyph.codex:
        _paintCodex(canvas);
      case HerdrAgentGlyph.agy:
        _paintAgy(canvas);
      case HerdrAgentGlyph.generic:
        _paintGeneric(canvas);
    }

    canvas.restore();
  }

  void _paintClaude(Canvas canvas) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    const rays = <(Offset, Offset)>[
      (Offset(8.0, 1.4), Offset(8.0, 5.2)),
      (Offset(8.0, 10.8), Offset(8.0, 14.6)),
      (Offset(1.4, 8.0), Offset(5.2, 8.0)),
      (Offset(10.8, 8.0), Offset(14.6, 8.0)),
      (Offset(3.3, 3.3), Offset(6.0, 6.0)),
      (Offset(10.0, 10.0), Offset(12.7, 12.7)),
      (Offset(12.7, 3.3), Offset(10.0, 6.0)),
      (Offset(6.0, 10.0), Offset(3.3, 12.7)),
    ];
    for (final (a, b) in rays) {
      canvas.drawLine(a, b, paint);
    }
  }

  void _paintCodex(Canvas canvas) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final petal = Path()
      ..moveTo(6.4, 5.2)
      ..lineTo(6.4, 3.4)
      ..arcToPoint(
        const Offset(10.1, 2.8),
        radius: const Radius.elliptical(1.9, 1.9),
        clockwise: true,
        largeArc: false,
      )
      ..lineTo(11.5, 3.6)
      ..lineTo(9.3, 6.8);

    for (var i = 0; i < 6; i++) {
      canvas.save();
      canvas.translate(8.0, 8.0);
      canvas.rotate(i * _sixtyDegreesRadians);
      canvas.translate(-8.0, -8.0);
      canvas.drawPath(petal, paint);
      canvas.restore();
    }
  }

  void _paintAgy(Canvas canvas) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.45
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final arch = Path()
      ..moveTo(2.8, 13.4)
      ..lineTo(7.2, 2.8)
      ..quadraticBezierTo(8.0, 1.5, 8.8, 2.8)
      ..lineTo(13.2, 13.4);
    final crossbar = Path()
      ..moveTo(4.6, 10.2)
      ..quadraticBezierTo(8.0, 7.9, 11.4, 10.2);

    canvas.drawPath(arch, paint);
    canvas.drawPath(crossbar, paint);
  }

  void _paintGeneric(Canvas canvas) {
    final stroke = Paint()
      ..color = color
      ..strokeWidth = 1.35
      ..strokeCap = StrokeCap.square
      ..strokeJoin = StrokeJoin.miter
      ..style = PaintingStyle.stroke;

    final frame = Path()
      ..moveTo(8.0, 2.0)
      ..lineTo(14.0, 8.0)
      ..lineTo(8.0, 14.0)
      ..lineTo(2.0, 8.0)
      ..close();
    canvas.drawPath(frame, stroke);

    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    canvas.drawRect(const Rect.fromLTWH(6.75, 6.75, 2.5, 2.5), fill);
  }

  @override
  bool shouldRepaint(_AgentGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph || oldDelegate.color != color;
}
