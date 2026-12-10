import 'dart:ui' show clampDouble;

import 'package:material_ui/material_ui.dart';

import 'chip_layout_metrics.dart';
import 'herdr_icons.dart';
import 'herdr_theme.dart';

/// Borderless two-tone `KEY value` CLI chip (`height: 18`, `0px` geometry)
/// per `NAV.md` §3 and §4.0.
class HerdrChip extends StatelessWidget {
  const HerdrChip({
    super.key,
    required this.label,
    this.value,
    this.tone = HerdrTone.neutral,
    this.maxWidth = 128,
  });

  final String label;
  final String? value;
  final HerdrTone tone;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final palette = tokens.tonePalette(tone);
    final labelStyle = DefaultTextStyle.of(context).style
        .merge(chipLabelTextStyle(tokens, palette.foreground));
    final valueStyle = DefaultTextStyle.of(context).style
        .merge(chipValueTextStyle(tokens));
    final upperLabel = label.toUpperCase();
    final textDirection = Directionality.maybeOf(context) ?? TextDirection.ltr;

    final labelWidget = Text(
      upperLabel,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: labelStyle,
    );

    Widget buildChipRow(double availableWidth) {
      final innerAvail = clampDouble(availableWidth - 10, 0, availableWidth);
      if (value == null) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [Flexible(child: labelWidget)],
        );
      }

      final keyWidth = measureTextWidth(
        context,
        upperLabel,
        labelStyle,
        textDirection: textDirection,
      );
      final maxKeyWithValue = clampDouble(
        innerAvail - HerdrSpacing.space4,
        0,
        innerAvail,
      );
      if (keyWidth >= maxKeyWithValue) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [Flexible(child: labelWidget)],
        );
      }

      return Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxKeyWithValue),
            child: labelWidget,
          ),
          const SizedBox(width: HerdrSpacing.space4),
          Flexible(
            child: Text(
              value!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: valueStyle,
            ),
          ),
        ],
      );
    }

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: maxWidth,
        minHeight: 18,
        maxHeight: 18,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final resolvedMaxWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : maxWidth;
          return Container(
            height: 18,
            padding: const EdgeInsets.symmetric(horizontal: 5),
            color: palette.background,
            child: Center(
              widthFactor: 1,
              child: buildChipRow(resolvedMaxWidth),
            ),
          );
        },
      ),
    );
  }
}

/// Semantic status chip (`0px`) with optional leading indicator square dot.
class HerdrStatusPill extends StatelessWidget {
  const HerdrStatusPill({
    super.key,
    required this.tone,
    required this.label,
    this.showDot = false,
  });

  final HerdrTone tone;
  final String label;
  final bool showDot;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final palette = tokens.tonePalette(tone);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: palette.background,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(tokens.radiusPill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(width: 6, height: 6, color: palette.foreground),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              softWrap: true,
              style: tokens.monoS.copyWith(
                color: palette.foreground,
                height: herdrChipLineHeight,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Subtle borderless monospace action cue (`DETAILS`, `RESYNC`, `RETRY`) used
/// inside clickable banners and recovery rows (`NAV.md` §3 & §4.0). An optional
/// trailing [icon] is a filled `caret-*` (an arrow inside a text label).
class HerdrActionCue extends StatelessWidget {
  const HerdrActionCue({
    super.key,
    required this.label,
    this.accent = false,
    this.icon,
  }) : assert(
         icon == null ||
             icon == HerdrIconName.caretRight ||
             icon == HerdrIconName.caretDown ||
             icon == HerdrIconName.caretUp,
         'an arrow inside a text label is a filled caret',
       );

  final String label;
  final bool accent;
  final HerdrIconName? icon;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final color = accent ? tokens.accent : tokens.fg;
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: tokens.monoS.copyWith(
        color: color,
        height: 1.0,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.44,
      ),
    );
    if (icon == null) return text;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: text),
        const SizedBox(width: HerdrSpacing.space4),
        IconTheme.merge(
          data: IconThemeData(color: color),
          child: HerdrIcon(icon!),
        ),
      ],
    );
  }
}

/// Bordered `0px` CLI notice banner (`3px` semantic left border + `1px` bottom
/// border) supporting actionable `onTap` + horizontal trailing slot.
class HerdrBanner extends StatelessWidget {
  const HerdrBanner({
    super.key,
    required this.tone,
    required this.title,
    this.message,
    this.body,
    this.actions = const <Widget>[],
    this.trailing,
    this.onTap,
    this.semanticLabel,
    this.inset = 0,
  }) : assert(
         inset == 0 || inset == 8 || inset == 12,
         'a banner inset is 0 (none), 12 (content screens) or 8 (feed)',
       );

  /// Margin on every side: `12` (screen gutter of content screens), `8` (the
  /// feed's gutter) or `0` (none). A banner is never full-bleed: outside a
  /// padded parent or a modal it carries an inset, and its neighbour drops its
  /// own padding on that side.
  final double inset;

  final HerdrTone tone;
  final String title;
  final String? message;
  final Widget? body;
  final List<Widget> actions;
  final Widget? trailing;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final palette = tokens.tonePalette(tone);

    final mainColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: tokens.monoM.copyWith(
            color: palette.foreground,
            height: 1.25,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (message != null && message!.isNotEmpty) ...[
          const SizedBox(height: HerdrSpacing.space4),
          Text(
            message!,
            style: tokens.textM.copyWith(color: tokens.fg, height: 1.35),
          ),
        ],
        if (body != null) ...[
          const SizedBox(height: HerdrSpacing.space8),
          body!,
        ],
        if (actions.isNotEmpty) ...[
          const SizedBox(height: HerdrSpacing.space8),
          Wrap(
            spacing: HerdrSpacing.space8,
            runSpacing: HerdrSpacing.space8,
            children: actions,
          ),
        ],
      ],
    );

    final innerContent = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: HerdrSpacing.space10,
        vertical: HerdrSpacing.space8,
      ),
      child: trailing == null
          ? mainColumn
          : Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: mainColumn),
                const SizedBox(width: HerdrSpacing.space10),
                trailing!,
              ],
            ),
    );

    final interactive = onTap == null
        ? innerContent
        : Material(
            color: Colors.transparent,
            child: InkWell(
              excludeFromSemantics: semanticLabel != null,
              onTap: onTap,
              child: innerContent,
            ),
          );

    final box = Container(
      decoration: BoxDecoration(
        color: palette.background,
        border: Border(
          left: BorderSide(color: palette.border, width: 3),
          bottom: BorderSide(color: tokens.border),
        ),
        borderRadius: BorderRadius.circular(tokens.radiusBanner),
      ),
      child: interactive,
    );

    final Widget result = semanticLabel == null
        ? box
        : Semantics(
            container: true,
            button: onTap != null,
            label: semanticLabel,
            onTap: onTap,
            child: ExcludeSemantics(child: box),
          );
    if (inset == 0) return result;
    return Padding(padding: EdgeInsets.all(inset), child: result);
  }
}
