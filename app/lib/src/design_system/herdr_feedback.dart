import 'dart:ui' show clampDouble;

import 'package:material_ui/material_ui.dart';

import 'chip_layout_metrics.dart';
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
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tokens.monoBody.copyWith(
                color: palette.foreground,
                fontSize: 10,
                height: 1.2,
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

/// Bordered `0px` CLI notice banner (`1px` semantic border + subtle fill).
class HerdrBanner extends StatelessWidget {
  const HerdrBanner({
    super.key,
    required this.tone,
    required this.title,
    this.message,
    this.body,
    this.actions = const <Widget>[],
  });

  final HerdrTone tone;
  final String title;
  final String? message;
  final Widget? body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final palette = tokens.tonePalette(tone);

    return Container(
      padding: const EdgeInsets.all(HerdrSpacing.space12),
      decoration: BoxDecoration(
        color: palette.background,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(tokens.radiusCard),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: tokens.monoBody.copyWith(
              color: palette.foreground,
              fontSize: 12.5,
              height: 1.25,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (message != null && message!.isNotEmpty) ...[
            const SizedBox(height: HerdrSpacing.space6),
            Text(
              message!,
              style: TextStyle(color: tokens.fg, fontSize: 12.5, height: 1.4),
            ),
          ],
          if (body != null) ...[
            const SizedBox(height: HerdrSpacing.space8),
            body!,
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: HerdrSpacing.space10),
            Wrap(
              spacing: HerdrSpacing.space8,
              runSpacing: HerdrSpacing.space8,
              children: actions,
            ),
          ],
        ],
      ),
    );
  }
}
