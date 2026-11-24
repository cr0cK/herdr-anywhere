import 'package:material_ui/material_ui.dart';

import 'herdr_theme.dart';

/// Semantic status pill with optional leading indicator dot.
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
          horizontal: HerdrSpacing.space10,
          vertical: HerdrSpacing.space4,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showDot) ...[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: palette.foreground,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: HerdrSpacing.space6),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.foreground,
                  fontSize: 11,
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

/// Semantic alert/info banner with bold title, body content, and optional actions.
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
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(tokens.radiusBanner),
      ),
      padding: const EdgeInsets.all(HerdrSpacing.space12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: TextStyle(
              color: tokens.fg,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (message != null) ...[
            const SizedBox(height: HerdrSpacing.space6),
            Text(
              message!,
              style: TextStyle(
                color: tokens.fg,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
          ],
          if (body != null) ...[
            const SizedBox(height: HerdrSpacing.space6),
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
