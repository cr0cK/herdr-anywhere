import 'package:material_ui/material_ui.dart';

import 'herdr_theme.dart';

/// Bordered `bg`-tinted box rendering selectable monospace text for
/// fingerprints, host targets, and Tailscale check URLs.
class HerdrMonoBox extends StatelessWidget {
  const HerdrMonoBox({
    super.key,
    required this.text,
    this.padding = const EdgeInsets.all(HerdrSpacing.space10),
    this.style,
  });

  final String text;
  final EdgeInsetsGeometry padding;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: tokens.bg,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusControl),
      ),
      padding: padding,
      child: SelectableText(text, style: style ?? tokens.monoBox),
    );
  }
}

/// Entry displayed in a [HerdrKeyValueList].
@immutable
class HerdrKeyValueRow {
  const HerdrKeyValueRow({
    required this.label,
    required this.value,
    this.monospaceValue = false,
    this.valueWidget,
  });

  final String label;
  final String value;
  final bool monospaceValue;
  final Widget? valueWidget;
}

/// Aligned label/value list for diagnostics, probe summaries, and `WS-DETAIL`.
///
/// Uses `tokens.surface` on both key and value columns with a `1px`
/// `tokens.border` vertical divider per `NAV.md` §4.1.
class HerdrKeyValueList extends StatelessWidget {
  const HerdrKeyValueList({
    super.key,
    required this.rows,
    this.labelWidth = 118,
    this.rowSpacing = HerdrSpacing.space6,
    this.showRowDividers = true,
  });

  final List<HerdrKeyValueRow> rows;
  final double labelWidth;
  final double rowSpacing;
  final bool showRowDividers;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++)
          DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.surface,
              border: showRowDividers
                  ? Border(bottom: BorderSide(color: tokens.border))
                  : null,
            ),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    width: labelWidth,
                    color: tokens.surface,
                    padding: const EdgeInsets.symmetric(
                      horizontal: HerdrSpacing.space10,
                      vertical: HerdrSpacing.space6,
                    ),
                    alignment: Alignment.centerLeft,
                    child: Text(
                      rows[i].label,
                      style: tokens.monoBody.copyWith(
                        color: tokens.muted,
                        fontSize: 11.5,
                        height: 1.3,
                      ),
                    ),
                  ),
                  Container(width: 1, color: tokens.border),
                  Expanded(
                    child: Container(
                      color: tokens.surface,
                      padding: const EdgeInsets.symmetric(
                        horizontal: HerdrSpacing.space10,
                        vertical: HerdrSpacing.space6,
                      ),
                      alignment: Alignment.centerLeft,
                      child:
                          rows[i].valueWidget ??
                          Text(
                            rows[i].value,
                            style: rows[i].monospaceValue
                                ? tokens.monoBody.copyWith(
                                    color: tokens.fg,
                                    fontSize: 11.5,
                                    height: 1.3,
                                    fontWeight: FontWeight.w500,
                                  )
                                : TextStyle(
                                    fontFamily: HerdrTypography.uiFamily,
                                    color: tokens.fg,
                                    fontSize: 12,
                                    height: 1.3,
                                    fontWeight: FontWeight.w500,
                                  ),
                          ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
