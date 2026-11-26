import 'package:material_ui/material_ui.dart';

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

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: maxWidth,
        minHeight: 18,
        maxHeight: 18,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5),
        color: palette.background,
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Flexible(
              child: Text(
                label.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tokens.monoBody.copyWith(
                  color: palette.foreground,
                  fontSize: 9.5,
                  height: 18 / 9.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.38,
                ),
              ),
            ),
            if (value != null) ...[
              const SizedBox(width: HerdrSpacing.space4),
              Flexible(
                child: Text(
                  value!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.monoBody.copyWith(
                    color: tokens.fg,
                    fontSize: 11,
                    height: 18 / 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ],
        ),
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

    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(tokens.radiusPill),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: HerdrSpacing.space8,
          vertical: HerdrSpacing.space4,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showDot) ...[
              Container(width: 6, height: 6, color: palette.foreground),
              const SizedBox(width: HerdrSpacing.space6),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tokens.monoBody.copyWith(
                  color: palette.foreground,
                  fontSize: 11,
                  height: 1.15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Semantic CLI alert/info banner (`0px`, `3px` left accent rail, bold mono
/// title, body content, and optional actions).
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
      width: double.infinity,
      decoration: BoxDecoration(
        color: palette.background,
        border: Border(
          left: BorderSide(color: palette.border, width: 3),
          top: BorderSide(color: tokens.border),
          right: BorderSide(color: tokens.border),
          bottom: BorderSide(color: tokens.border),
        ),
        borderRadius: BorderRadius.circular(tokens.radiusBanner),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: HerdrSpacing.space10,
        vertical: HerdrSpacing.space8,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: tokens.monoBody.copyWith(
              color: tokens.fg,
              fontSize: 12,
              height: 1.3,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (message != null) ...[
            const SizedBox(height: HerdrSpacing.space4),
            Text(
              message!,
              style: TextStyle(color: tokens.fg, fontSize: 12, height: 1.4),
            ),
          ],
          if (body != null) ...[
            const SizedBox(height: HerdrSpacing.space6),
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
      ),
    );
  }
}
