import 'package:material_ui/material_ui.dart';

import 'herdr_buttons.dart';
import 'herdr_icons.dart';
import 'herdr_theme.dart';

enum HerdrKeyTone { neutral, primary, danger }

class HerdrKeyChip extends StatelessWidget {
  const HerdrKeyChip({
    super.key,
    required this.label,
    required this.onPressed,
    this.tone = HerdrKeyTone.neutral,
    this.selected = false,
    this.compact = false,
    this.clip = false,
  }) : icon = null;

  const HerdrKeyChip.icon({
    super.key,
    required String semanticsLabel,
    required HerdrIconName this.icon,
    required this.onPressed,
    this.compact = false,
  }) : label = semanticsLabel,
       tone = HerdrKeyTone.neutral,
       selected = false,
       clip = false;

  final String label;
  final VoidCallback? onPressed;
  final HerdrIconName? icon;
  final HerdrKeyTone tone;
  final bool selected;
  final bool compact;
  final bool clip;

  double get _padding => clip ? HerdrSpacing.space8 : 0;
  static const _replyMax = 128.0;

  TextStyle _style(HerdrThemeTokens tokens) => tokens.monoM.copyWith(
    inherit: false,
    height: 1,
    fontWeight: FontWeight.w600,
  );

  double _minimumWidth(BuildContext context) {
    if (icon != null) return HerdrSizes.iconS;
    final painter = TextPainter(
      text: TextSpan(text: label, style: _style(context.herdrTheme)),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width + 2 * _padding;
    painter.dispose();
    return width.ceilToDouble();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final enabled = onPressed != null;
    final filled = tone == HerdrKeyTone.primary;
    final color = switch (tone) {
      HerdrKeyTone.primary => tokens.accentFg,
      HerdrKeyTone.danger => tokens.danger,
      HerdrKeyTone.neutral => selected ? tokens.accent : tokens.fg,
    };
    final border = switch (tone) {
      HerdrKeyTone.primary => tokens.accent,
      HerdrKeyTone.danger => tokens.danger,
      HerdrKeyTone.neutral => selected ? tokens.accent : tokens.borderStrong,
    };
    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected ? true : null,
      label: label,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: CustomPaint(
          foregroundPainter: enabled
              ? null
              : HerdrDashedBorderPainter(color: tokens.borderStrong),
          child: Material(
            color: !enabled
                ? null
                : filled
                ? tokens.accent
                : selected
                ? Color.alphaBlend(tokens.accBg, tokens.surfaceElevated)
                : tokens.surfaceElevated,
            type: enabled ? MaterialType.canvas : MaterialType.transparency,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(tokens.radiusControlCompact),
              side: enabled ? BorderSide(color: border) : BorderSide.none,
            ),
            child: InkWell(
              onTap: onPressed,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: compact ? 22 : 26,
                  maxWidth: clip ? _replyMax : double.infinity,
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: _padding),
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: icon == null
                        ? Text(
                            label,
                            maxLines: 1,
                            softWrap: false,
                            overflow: clip
                                ? TextOverflow.ellipsis
                                : TextOverflow.clip,
                            style: _style(
                              tokens,
                            ).copyWith(color: enabled ? color : tokens.muted),
                          )
                        : IconTheme.merge(
                            data: IconThemeData(
                              color: enabled ? color : tokens.muted,
                            ),
                            child: HerdrIcon(icon!),
                          ),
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

enum HerdrKeyRowKind { keys, drawer, replies }

class HerdrKeyRow extends StatelessWidget {
  const HerdrKeyRow({
    super.key,
    required this.chips,
    required this.kind,
    this.more,
    this.compact = false,
  });

  final List<HerdrKeyChip> chips;
  final HerdrKeyRowKind kind;
  final HerdrKeyChip? more;
  final bool compact;

  static const _gap = HerdrSpacing.space2;

  List<Widget> _spaced(List<Widget> widgets) => [
    for (var i = 0; i < widgets.length; i++) ...[
      if (i > 0) const SizedBox(width: _gap),
      widgets[i],
    ],
  ];

  Widget _equalRow(List<HerdrKeyChip> row) =>
      Row(children: _spaced([for (final chip in row) Expanded(child: chip)]));

  double _equalWidth(int count, double widest) =>
      count * (widest + _gap) - _gap;

  Widget _drawer(List<double> widths, double available) {
    final rows = <Widget>[];
    var start = 0;
    var widest = 0.0;
    for (var index = 0; index < chips.length; index++) {
      final next = widest > widths[index] ? widest : widths[index];
      if (index > start && _equalWidth(index - start + 1, next) > available) {
        rows.add(_equalRow(chips.sublist(start, index)));
        start = index;
        widest = widths[index];
      } else {
        widest = next;
      }
    }
    if (start < chips.length) rows.add(_equalRow(chips.sublist(start)));
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: _gap,
      children: rows,
    );
  }

  Widget _scroller(List<Widget> children) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(mainAxisSize: MainAxisSize.min, children: _spaced(children)),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final drawer = kind == HerdrKeyRowKind.drawer;
    final replies = kind == HerdrKeyRowKind.replies;
    return Container(
      constraints: BoxConstraints(minHeight: compact ? 30 : 36),
      decoration: BoxDecoration(
        color: replies
            ? Color.alphaBlend(tokens.accBg, tokens.surfaceElevated)
            : tokens.surfaceElevated,
        border: Border(
          top: BorderSide(color: drawer ? tokens.accent : tokens.border),
        ),
      ),
      alignment: AlignmentDirectional.centerStart,
      padding: EdgeInsets.symmetric(
        horizontal: HerdrSpacing.space6,
        vertical: drawer ? HerdrSpacing.space4 : 0,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (replies) return _scroller(chips);
          final moreChip = more;
          final all = [...chips, ?moreChip];
          final widths = [for (final chip in all) chip._minimumWidth(context)];
          final available = constraints.maxWidth;
          if (drawer) return _drawer(widths, available);
          final widest = widths.fold(0.0, (a, b) => a > b ? a : b);
          if (_equalWidth(all.length, widest) <= available) {
            return _equalRow(all);
          }
          return Row(
            children: _spaced([
              Expanded(
                child: _scroller([
                  for (final chip in chips)
                    SizedBox(width: widest, child: chip),
                ]),
              ),
              if (moreChip != null) SizedBox(width: widest, child: moreChip),
            ]),
          );
        },
      ),
    );
  }
}

class TerminalComposerBar extends StatelessWidget {
  const TerminalComposerBar({
    super.key,
    required this.controller,
    required this.onChanged,
    required this.onSend,
    required this.enabled,
    required this.sending,
    this.compact = false,
    this.twoLines = false,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final VoidCallback? onSend;
  final bool enabled;
  final bool sending;
  final bool compact;
  final bool twoLines;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final controlHeight = compact ? 28.0 : 36.0;
    final subdued = sending || !enabled;
    final textStyle = tokens.monoS.copyWith(
      color: subdued ? tokens.muted : tokens.fg,
      height: 1.3,
    );
    final canSend = enabled && onSend != null && !sending;
    final highlighted = enabled && (canSend || sending);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: HerdrSpacing.space8,
          vertical: compact ? HerdrSpacing.space4 : 5,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            const SizedBox.shrink(key: ValueKey('terminal-mic-slot')),
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: subdued ? tokens.surfaceElevated : tokens.bg,
                  border: subdued
                      ? null
                      : Border.all(color: tokens.borderStrong),
                ),
                child: CustomPaint(
                  foregroundPainter: subdued
                      ? HerdrDashedBorderPainter(color: tokens.borderStrong)
                      : null,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: controlHeight),
                    child: Semantics(
                      label: 'Terminal input',
                      child: TextField(
                        controller: controller,
                        onChanged: onChanged,
                        enabled: enabled,
                        readOnly: sending,
                        minLines: 1,
                        maxLines: twoLines ? 2 : 4,
                        textInputAction: TextInputAction.send,
                        onEditingComplete: () {},
                        onSubmitted: (_) => onSend?.call(),
                        style: textStyle,
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: HerdrSpacing.space8,
                            vertical: HerdrSpacing.space6,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 5),
            SizedBox(
              width: 52,
              height: controlHeight,
              child: Semantics(
                button: true,
                enabled: canSend,
                child: CustomPaint(
                  foregroundPainter: enabled
                      ? null
                      : HerdrDashedBorderPainter(color: tokens.borderStrong),
                  child: Material(
                    color: highlighted ? tokens.accent : tokens.surfaceElevated,
                    shape: RoundedRectangleBorder(
                      side: !enabled
                          ? BorderSide.none
                          : BorderSide(
                              color: highlighted
                                  ? tokens.accent
                                  : tokens.borderStrong,
                            ),
                    ),
                    child: InkWell(
                      onTap: canSend ? onSend : null,
                      child: Center(
                        child: Text(
                          sending ? '…' : 'SEND',
                          style: tokens.monoS.copyWith(
                            color: highlighted ? tokens.accentFg : tokens.muted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
