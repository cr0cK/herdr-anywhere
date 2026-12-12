import 'package:material_ui/material_ui.dart';

import 'herdr_ansi_palette.dart';
import 'herdr_icons.dart';
import 'herdr_theme.dart';

/// Inline span with the terminal's always-dark colors.
final class AnsiSpan extends TextSpan {
  AnsiSpan(
    String text,
    TextStyle style, {
    super.recognizer,
    double? wordSpacing,
    super.semanticsLabel,
  }) : super(
         text: text,
         style: style.copyWith(letterSpacing: 0, wordSpacing: wordSpacing),
       );

  static TextStyle resolveStyle({
    Color? fg,
    Color? bg,
    required bool inverse,
    required bool hidden,
    required bool linked,
    required bool dim,
    required bool underline,
    required bool strike,
    required bool bold,
    required bool italic,
  }) {
    var foreground = fg ?? HerdrAnsiPalette.fg;
    var background = bg ?? HerdrAnsiPalette.bg;
    if (inverse) {
      (foreground, background) = (background, foreground);
    }
    if (linked) foreground = HerdrAnsiPalette.link;
    if (dim) {
      foreground = Color.lerp(foreground, background, 0.6)!;
    }
    final decorations = <TextDecoration>[
      if (linked || underline) TextDecoration.underline,
      if (strike) TextDecoration.lineThrough,
    ];
    return TextStyle(
      color: hidden ? Colors.transparent : foreground,
      backgroundColor: bg == null && !inverse ? null : background,
      fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
      fontStyle: italic ? FontStyle.italic : FontStyle.normal,
      decoration: hidden || decorations.isEmpty
          ? TextDecoration.none
          : TextDecoration.combine(decorations),
    );
  }
}

class TerminalTailChip extends StatelessWidget {
  const TerminalTailChip({
    super.key,
    required this.onPressed,
    this.hasNewOutput = false,
  });

  final VoidCallback onPressed;
  final bool hasNewOutput;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final label = tokens.monoS.copyWith(
      color: tokens.fg,
      fontWeight: FontWeight.w700,
      height: 1,
    );
    return Material(
      color: tokens.surfaceElevated,
      shape: Border.all(color: tokens.accent),
      child: InkWell(
        onTap: onPressed,
        child: SizedBox(
          height: 26,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const HerdrIcon(HerdrIconName.caretDown),
                const SizedBox(width: HerdrSpacing.space6),
                Text('BOTTOM', style: label),
                if (hasNewOutput) ...[
                  const SizedBox(width: HerdrSpacing.space6),
                  ColoredBox(
                    color: tokens.accent,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: HerdrSpacing.space4,
                      ),
                      child: Text(
                        'NEW',
                        style: label.copyWith(color: tokens.accentFg),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum TerminalMetaStatus {
  live('· LIVE'),
  syncing('· SYNCING…'),
  stale('· STALE'),
  degraded('· STREAM DEGRADED');

  const TerminalMetaStatus(this.label);
  final String label;
}

class TerminalMetaLine extends StatelessWidget {
  const TerminalMetaLine({
    super.key,
    required this.metadata,
    this.status,
    this.onRetryStream,
    this.inset = true,
  });

  final String metadata;
  final TerminalMetaStatus? status;
  final VoidCallback? onRetryStream;
  final bool inset;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final style = tokens.textTerminalMeta.copyWith(color: tokens.muted);
    final label = status;
    final meta = Text(
      metadata,
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    Widget line = label == null
        ? meta
        : Row(
            children: [
              Flexible(child: meta),
              const SizedBox(width: HerdrSpacing.space6),
              Text(
                label.label,
                maxLines: 1,
                softWrap: false,
                style: style.copyWith(
                  color: label == TerminalMetaStatus.live
                      ? tokens.ok
                      : tokens.warn,
                ),
              ),
            ],
          );
    final retry = onRetryStream;
    if (label == TerminalMetaStatus.degraded && retry != null) {
      line = Semantics(
        button: true,
        label: 'Targeted pane stream degraded, tap to retry',
        onTap: retry,
        child: ExcludeSemantics(
          child: InkWell(onTap: retry, child: line),
        ),
      );
    }
    if (!inset) return line;
    return Container(
      decoration: BoxDecoration(
        color: tokens.bg,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      alignment: AlignmentDirectional.centerStart,
      padding: const EdgeInsets.symmetric(
        horizontal: HerdrSpacing.space10,
        vertical: HerdrSpacing.space6,
      ),
      child: line,
    );
  }
}
