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

/// Aligned label/value list for diagnostics and probe summaries.
class HerdrKeyValueList extends StatelessWidget {
  const HerdrKeyValueList({
    super.key,
    required this.rows,
    this.labelWidth = 118,
    this.rowSpacing = HerdrSpacing.space6,
  });

  final List<HerdrKeyValueRow> rows;
  final double labelWidth;
  final double rowSpacing;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) SizedBox(height: rowSpacing),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: labelWidth,
                child: Text(
                  rows[i].label,
                  style: TextStyle(color: tokens.muted, fontSize: 12.5),
                ),
              ),
              const SizedBox(width: HerdrSpacing.space10),
              Expanded(
                child:
                    rows[i].valueWidget ??
                    Text(
                      rows[i].value,
                      style: rows[i].monospaceValue
                          ? tokens.monoBody.copyWith(
                              fontWeight: FontWeight.w500,
                            )
                          : TextStyle(
                              color: tokens.fg,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                    ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
