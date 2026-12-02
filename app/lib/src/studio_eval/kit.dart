import 'package:flutter/widgets.dart';

import 'icons.dart';
import 'tokens.dart';

/// The theme of the studio tree: the color instance of the active theme.
class StudioScope extends InheritedWidget {
  const StudioScope({super.key, required this.colors, required super.child});

  final StudioColors colors;

  static StudioColors of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<StudioScope>();
    assert(scope != null, 'No StudioScope above this context');
    return scope!.colors;
  }

  @override
  bool updateShouldNotify(StudioScope old) => old.colors != colors;
}

// ---------------------------------------------------------------------------
// Primitives
// ---------------------------------------------------------------------------

TextStyle roleStyle(String role) => switch (role) {
  'display' => StudioType.display,
  'title' => StudioType.title,
  'heading' => StudioType.heading,
  'body' => StudioType.body,
  'label' => StudioType.label,
  'caption' => StudioType.caption,
  'code' => StudioType.code,
  _ => throw ArgumentError('Unknown type role $role'),
};

double measureText(String text, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// A `Stack` primitive: a `Column` that stretches its children, with a gap.
class StudioStack extends StatelessWidget {
  const StudioStack({super.key, required this.gap, required this.children, this.crossAxisAlignment = CrossAxisAlignment.stretch});

  final double gap;
  final List<Widget> children;
  final CrossAxisAlignment crossAxisAlignment;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: crossAxisAlignment,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) SizedBox(height: gap),
          children[i],
        ],
      ],
    );
  }
}

/// An `Inline` primitive with `wrap`: a `Wrap`, centered on the cross axis.
class StudioInline extends StatelessWidget {
  const StudioInline({super.key, required this.gap, required this.children});

  final double gap;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: gap,
      runSpacing: gap,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
  }
}

/// The `Text` primitive: the type role, at most 65ch wide (`code`: no limit).
class StudioText extends StatelessWidget {
  const StudioText(this.text, {super.key, required this.role, this.color});

  final String text;
  final String role;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    var style = roleStyle(role);
    if (color != null) style = style.copyWith(color: color);
    final merged = DefaultTextStyle.of(context).style.merge(style);
    final text = Text(this.text, style: style);
    if (role == 'code') return text;
    final ch = measureText('0', merged);
    return ConstrainedBox(constraints: BoxConstraints(maxWidth: 65 * ch), child: text);
  }
}

/// Text with `overflow-wrap: anywhere`: it wraps after a space, a hyphen or a
/// slash, moving a chunk to the next line when it does not fit, and breaks
/// inside a chunk only when the chunk alone is wider than the line.
class AnywhereText extends LeafRenderObjectWidget {
  const AnywhereText(this.text, {super.key, required this.style});

  final String text;
  final TextStyle style;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderAnywhereText(text, style);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderAnywhereText)
      ..text = text
      ..style = style;
  }
}

class _RenderAnywhereText extends RenderBox {
  _RenderAnywhereText(this._text, this._style);

  String _text;
  TextStyle _style;
  final TextPainter _painter = TextPainter(textDirection: TextDirection.ltr);

  set text(String value) {
    if (value == _text) return;
    _text = value;
    markNeedsLayout();
  }

  set style(TextStyle value) {
    if (value == _style) return;
    _style = value;
    markNeedsLayout();
  }

  double _width(String s) => measureText(s, _style);

  List<String> _chunks() {
    final chunks = <String>[];
    var start = 0;
    for (var i = 0; i < _text.length; i++) {
      final ch = _text[i];
      if (ch == ' ' || ch == '-' || ch == '/') {
        chunks.add(_text.substring(start, i + 1));
        start = i + 1;
      }
    }
    if (start < _text.length) chunks.add(_text.substring(start));
    return chunks;
  }

  String _wrap(double maxWidth) {
    final lines = <String>[];
    var line = '';
    for (final chunk in _chunks()) {
      if (_width((line + chunk).trimRight()) <= maxWidth) {
        line += chunk;
        continue;
      }
      if (line.isNotEmpty) {
        lines.add(line.trimRight());
        line = '';
      }
      if (_width(chunk.trimRight()) <= maxWidth) {
        line = chunk;
        continue;
      }
      for (final rune in chunk.runes) {
        final ch = String.fromCharCode(rune);
        if (line.isNotEmpty && _width(line + ch) > maxWidth) {
          lines.add(line);
          line = '';
        }
        line += ch;
      }
    }
    if (line.isNotEmpty) lines.add(line.trimRight());
    return lines.join('\n');
  }

  Size _layoutFor(double maxWidth) {
    _painter
      ..text = TextSpan(text: _wrap(maxWidth), style: _style)
      ..layout();
    return _painter.size;
  }

  @override
  double computeMinIntrinsicWidth(double height) => 0;

  @override
  double computeMaxIntrinsicWidth(double height) => _width(_text);

  @override
  double computeMinIntrinsicHeight(double width) => _layoutFor(width).height;

  @override
  double computeMaxIntrinsicHeight(double width) => _layoutFor(width).height;

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final size = _layoutFor(constraints.maxWidth);
    return constraints.constrain(Size(constraints.maxWidth, size.height));
  }

  @override
  void performLayout() {
    final size = _layoutFor(constraints.maxWidth);
    this.size = constraints.constrain(Size(constraints.maxWidth, size.height));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _layoutFor(size.width);
    _painter.paint(context.canvas, offset);
  }

  @override
  void dispose() {
    _painter.dispose();
    super.dispose();
  }
}

// ---------------------------------------------------------------------------
// Kit
// ---------------------------------------------------------------------------

enum ButtonKind { primary, secondary, ghost, destructive }

/// `Button`: variant `kind`, props `label`, `icon`; `width: full` is a stretch.
class Button extends StatelessWidget {
  const Button({super.key, required this.kind, required this.label, this.icon, this.onPress});

  final ButtonKind kind;
  final String label;
  final String? icon;
  final VoidCallback? onPress;

  /// The width the button takes when it is not stretched.
  double get naturalWidth {
    final text = measureText(label, StudioType.label);
    final width = StudioSize.borderThin * 2 + StudioSpace.s16 * 2 + (icon != null ? StudioSize.iconMd + StudioSpace.s8 : 0) + text;
    return width < StudioSize.controlMd ? StudioSize.controlMd : width;
  }

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    final (bg, border, fg) = switch (kind) {
      ButtonKind.primary => (c.primary, c.primary, c.onPrimary),
      ButtonKind.secondary => (c.surface, c.border, c.onSurface),
      ButtonKind.ghost => (null, c.surface.withAlpha(0), c.primary),
      ButtonKind.destructive => (c.danger, c.danger, c.onDanger),
    };
    return GestureDetector(
      onTap: onPress,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: StudioSize.controlMd, minHeight: StudioSize.controlMd),
        child: Container(
          decoration: BoxDecoration(color: bg, border: Border.all(color: border, width: StudioSize.borderThin)),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: StudioSpace.s8, horizontal: StudioSpace.s16),
            child: Align(
              widthFactor: 1,
              heightFactor: 1,
              child: IconTheme(
                data: IconThemeData(color: fg),
                child: DefaultTextStyle.merge(
                  style: StudioType.label.copyWith(color: fg),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (icon != null) ...[StudioIcon(icon!), const SizedBox(width: StudioSpace.s8)],
                      Text(label),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `Tag`: a read-only label, with an optional icon.
class Tag extends StatelessWidget {
  const Tag({super.key, required this.label, this.icon, this.minHeight});

  final String label;
  final String? icon;
  final double? minHeight;

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight ?? 0),
      child: Container(
        decoration: BoxDecoration(color: c.surface, border: Border.all(color: c.border, width: StudioSize.borderThin)),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: StudioSpace.s4, horizontal: StudioSpace.s8),
          child: IconTheme(
            data: IconThemeData(color: c.onSurface),
            child: DefaultTextStyle.merge(
              style: StudioType.caption.copyWith(color: c.onSurface),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[StudioIcon(icon!, size: StudioSize.iconSm), const SizedBox(width: StudioSpace.s4)],
                  Text(label),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `Status`: a tone from `kind`, always with its icon and its label.
class Status extends StatelessWidget {
  const Status({super.key, required this.label, required this.icon, required this.kind});

  final String label;
  final String icon;
  final String kind;

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    final (bg, fg) = switch (kind) {
      'success' => (c.surface, c.success),
      'warning' => (c.warning, c.onWarning),
      'danger' => (c.danger, c.onDanger),
      _ => (c.surface, c.info),
    };
    return Container(
      decoration: BoxDecoration(color: bg, border: Border.all(color: fg, width: StudioSize.borderThin)),
      child: Padding(
        padding: const EdgeInsets.all(StudioSpace.s4),
        child: IconTheme(
          data: IconThemeData(color: fg),
          child: DefaultTextStyle.merge(
            style: StudioType.caption.copyWith(color: fg),
            softWrap: false,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                StudioIcon(icon, size: StudioSize.iconSm),
                const SizedBox(width: StudioSpace.s4),
                Text(label),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `KeyValue`: a labelled read-only value, text or mono.
class KeyValue extends StatelessWidget {
  const KeyValue({super.key, required this.label, required this.value, this.mono = false});

  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: StudioSize.controlMd),
      child: ColoredBox(
        color: c.surface,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: StudioSpace.s12, horizontal: StudioSpace.s16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: StudioType.caption.copyWith(color: c.onSurfaceMuted)),
              const SizedBox(height: StudioSpace.s4),
              Text(value, style: (mono ? StudioType.code : StudioType.body).copyWith(color: c.onSurface)),
            ],
          ),
        ),
      ),
    );
  }
}

/// `ListItem`: icon, title, subtitle and meta, a trailing slot, a chevron and
/// a tags slot under the row.
class ListItem extends StatelessWidget {
  const ListItem({
    super.key,
    required this.title,
    this.subtitle,
    this.monoSubtitle = false,
    this.meta,
    this.icon,
    this.chevron = false,
    this.trailing,
    this.tags = const [],
    this.onPress,
  });

  final String title;
  final String? subtitle;
  final bool monoSubtitle;
  final String? meta;
  final String? icon;
  final bool chevron;
  final Widget? trailing;
  final List<Widget> tags;
  final VoidCallback? onPress;

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    final main = Row(
      children: [
        if (icon != null) ...[StudioIcon(icon!), const SizedBox(width: StudioSpace.s12)],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: StudioType.body),
              if (subtitle != null)
                monoSubtitle
                    ? AnywhereText(subtitle!, style: StudioType.code.copyWith(color: c.onSurfaceMuted))
                    : Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: StudioType.caption.copyWith(color: c.onSurfaceMuted)),
              if (meta != null)
                Text(meta!, maxLines: 1, overflow: TextOverflow.ellipsis, style: StudioType.caption.copyWith(color: c.onSurfaceMuted)),
            ],
          ),
        ),
      ],
    );
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: StudioSpace.s48 + StudioSpace.s8),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: GestureDetector(onTap: onPress, behavior: HitTestBehavior.opaque, child: Align(alignment: Alignment.centerLeft, child: main))),
            if (trailing != null) ...[
              const SizedBox(width: StudioSpace.s12),
              Align(alignment: Alignment.topCenter, child: trailing),
            ],
            if (chevron) ...[
              const SizedBox(width: StudioSpace.s12),
              Center(child: IconTheme(data: IconThemeData(color: c.onSurfaceMuted), child: const StudioIcon('chevron-right'))),
            ],
          ],
        ),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(
          bottom: BorderSide(color: c.border, width: StudioSize.borderThin),
          left: BorderSide(color: c.surface.withAlpha(0), width: StudioSize.borderThick),
        ),
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(color: c.onSurface),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: StudioSpace.s8, horizontal: StudioSpace.s16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              row,
              if (tags.isNotEmpty) ...[
                const SizedBox(height: StudioSpace.s8),
                Padding(
                  padding: const EdgeInsets.only(left: StudioSpace.s32),
                  child: Wrap(spacing: StudioSpace.s8, runSpacing: StudioSpace.s8, children: tags),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

enum BannerKind { info, success, warning, danger }

/// `Banner`: a thin row with an icon, a title, a label and its actions.
class Banner extends StatelessWidget {
  const Banner({super.key, required this.kind, required this.title, required this.label, required this.icon, this.actions = const []});

  final BannerKind kind;
  final String title;
  final String label;
  final String icon;
  final List<Button> actions;

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    final tone = switch (kind) {
      BannerKind.info => c.info,
      BannerKind.success => c.success,
      BannerKind.warning => c.warning,
      BannerKind.danger => c.danger,
    };
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: StudioType.label),
        Text(label, style: StudioType.caption),
      ],
    );
    final actionRow = Wrap(
      spacing: StudioSpace.s8,
      runSpacing: StudioSpace.s8,
      children: [
        for (final a in actions)
          // A compact outlined action: the same button, outline instead of fill.
          DefaultTextStyle.merge(
            style: TextStyle(color: c.onSurfaceRaised),
            child: IconTheme(
              data: IconThemeData(color: c.onSurfaceRaised),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: StudioSize.controlMd, minHeight: StudioSize.controlMd),
                child: Container(
                  decoration: BoxDecoration(border: Border.all(color: c.onSurfaceRaised, width: StudioSize.borderThin)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: StudioSpace.s8, horizontal: StudioSpace.s16),
                    child: Align(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (a.icon != null) ...[StudioIcon(a.icon!), const SizedBox(width: StudioSpace.s8)],
                          Text(a.label, style: StudioType.label.copyWith(color: c.onSurfaceRaised)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    return Container(
      decoration: BoxDecoration(color: c.surfaceRaised, border: Border.all(color: tone, width: StudioSize.borderThin)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: StudioSpace.s4, horizontal: StudioSpace.s12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // `flex-wrap: wrap`: the text takes at least size.column.md; the
            // actions go on their own line when they do not fit beside it.
            final actionsWidth = actions.isEmpty
                ? 0.0
                : actions.fold<double>(0, (sum, a) => sum + a.naturalWidth) + StudioSpace.s8 * (actions.length - 1);
            final oneLine = StudioSize.iconMd + StudioSpace.s8 + StudioSize.columnMd + (actions.isEmpty ? 0 : StudioSpace.s8 + actionsWidth) <= constraints.maxWidth;
            final head = Row(
              children: [
                IconTheme(data: IconThemeData(color: tone), child: StudioIcon(icon)),
                const SizedBox(width: StudioSpace.s8),
                Expanded(child: text),
                if (oneLine && actions.isNotEmpty) ...[const SizedBox(width: StudioSpace.s8), actionRow],
              ],
            );
            return DefaultTextStyle.merge(
              style: TextStyle(color: c.onSurfaceRaised),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  head,
                  if (!oneLine && actions.isNotEmpty) ...[const SizedBox(height: StudioSpace.s8), actionRow],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// `Segmented`: a single choice between the options, the value selected.
class Segmented extends StatelessWidget {
  const Segmented({super.key, required this.options, required this.value, this.onChange});

  final List<String> options;
  final String value;
  final ValueChanged<String>? onChange;

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border.all(color: c.border, width: StudioSize.borderThin)),
      child: Row(
        children: [
          for (var i = 0; i < options.length; i++)
            Expanded(
              child: GestureDetector(
                onTap: onChange == null ? null : () => onChange!(options[i]),
                behavior: HitTestBehavior.opaque,
                child: _Segment(label: options[i], selected: options[i] == value, first: i == 0),
              ),
            ),
        ],
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({required this.label, required this.selected, required this.first});

  final String label;
  final bool selected;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    final fg = selected ? c.onPrimary : c.onSurface;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: StudioSize.controlMd, minWidth: StudioSize.controlMd),
      child: Container(
        decoration: BoxDecoration(
          color: selected ? c.primary : c.surface,
          border: Border(
            bottom: BorderSide(color: selected ? c.onPrimary : c.surface, width: StudioSize.borderThick),
            left: first ? BorderSide.none : BorderSide(color: c.border, width: StudioSize.borderThin),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: StudioSpace.s8, horizontal: StudioSpace.s16),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: IconTheme(
              data: IconThemeData(color: fg),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (selected) ...[const StudioIcon('check'), const SizedBox(width: StudioSpace.s8)],
                  Text(label, style: StudioType.label.copyWith(color: fg)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `AppBar` with `kind: feed`: the actions at the start, the triage cell at
/// the end behind a thin rule.
class AppBar extends StatelessWidget {
  const AppBar.feed({super.key, required this.actions, required this.triage});

  final List<Widget> actions;
  final List<Widget> triage;

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border, width: StudioSize.borderThin)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: StudioSize.controlMd),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: Align(alignment: Alignment.centerLeft, child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: actions))),
              Container(
                decoration: BoxDecoration(border: Border(left: BorderSide(color: c.border, width: StudioSize.borderThin))),
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: triage),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// `IconButton` with `label: visible`: the icon over its caption.
class IconButton extends StatelessWidget {
  const IconButton.visible({super.key, required this.icon, required this.label, this.onPress});

  final String icon;
  final String label;
  final VoidCallback? onPress;

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    return GestureDetector(
      onTap: onPress,
      behavior: HitTestBehavior.opaque,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: StudioSize.controlMd, minHeight: StudioSize.controlMd),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: StudioSpace.s4, horizontal: StudioSpace.s8),
          child: IconTheme(
            data: IconThemeData(color: c.onSurface),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                StudioIcon(icon),
                const SizedBox(height: StudioSpace.s4),
                Text(label, style: StudioType.caption.copyWith(color: c.onSurface)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `NavBar`: the layout's primary navigation, a bottom bar at compact.
class NavBar extends StatelessWidget {
  const NavBar({super.key, required this.items});

  final List<Widget> items;

  @override
  Widget build(BuildContext context) {
    final c = StudioScope.of(context);
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.border, width: StudioSize.borderThin)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: StudioSpace.s8, horizontal: StudioSpace.s16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: StudioSize.controlMd),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: items),
        ),
      ),
    );
  }
}
