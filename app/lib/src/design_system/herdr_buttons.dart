import 'package:material_ui/material_ui.dart';

import 'chip_layout_metrics.dart';
import 'herdr_icons.dart';
import 'herdr_motion.dart';
import 'herdr_theme.dart';

ButtonStyle _sharedButtonStyle({
  required HerdrThemeTokens tokens,
  required Color backgroundColor,
  required Color foregroundColor,
  Color? borderColor,
  required bool compact,
  Size? minimumSize,
  MaterialTapTargetSize tapTargetSize = MaterialTapTargetSize.shrinkWrap,
  EdgeInsetsGeometry? paddingOverride,
}) {
  final radius = compact ? tokens.radiusControlCompact : tokens.radiusControl;
  final padding = paddingOverride ?? herdrButtonPadding(compact: compact);
  final resolvedMinSize = minimumSize ?? Size(48, compact ? 32 : 40);

  return ButtonStyle(
    minimumSize: WidgetStatePropertyAll<Size>(resolvedMinSize),
    tapTargetSize: tapTargetSize,
    visualDensity: VisualDensity.standard,
    padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(padding),
    backgroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
      if (states.contains(WidgetState.disabled)) {
        return backgroundColor == Colors.transparent
            ? Colors.transparent
            : tokens.surfaceElevated;
      }
      return backgroundColor;
    }),
    foregroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
      if (states.contains(WidgetState.disabled)) {
        return tokens.muted;
      }
      return foregroundColor;
    }),
    overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
      if (states.contains(WidgetState.pressed)) {
        return foregroundColor.withValues(alpha: 0.06);
      }
      if (states.contains(WidgetState.hovered) ||
          states.contains(WidgetState.focused)) {
        return foregroundColor.withValues(alpha: 0.04);
      }
      return null;
    }),
    side: WidgetStateProperty.resolveWith<BorderSide?>((states) {
      if (states.contains(WidgetState.disabled)) {
        return BorderSide(color: tokens.borderStrong);
      }
      if (borderColor == null) return null;
      return BorderSide(color: borderColor);
    }),
    shape: WidgetStatePropertyAll<OutlinedBorder>(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
    ),
    textStyle: WidgetStatePropertyAll<TextStyle>(
      herdrButtonTextStyle(tokens, compact: compact),
    ),
    elevation: const WidgetStatePropertyAll<double>(0),
  );
}

Widget _buttonChild(String label, HerdrIconName? icon) {
  if (icon == null) {
    return Text(label, textAlign: TextAlign.center);
  }
  return Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      HerdrIcon(icon),
      const SizedBox(width: HerdrSpacing.space6),
      Flexible(child: Text(label, textAlign: TextAlign.center)),
    ],
  );
}

Widget _maybeExpand(bool expanded, Widget child) {
  return expanded ? SizedBox(width: double.infinity, child: child) : child;
}

/// Primary CTA filled button (`accent` / `accentFg`) with `40dp` Portrait/Tablet
/// and `32dp` Landscape height.
class HerdrPrimaryButton extends StatelessWidget {
  const HerdrPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.compact = false,
    this.expanded = false,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final HerdrIconName? icon;
  final bool compact;
  final bool expanded;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final effectiveCompact = compact || isHerdrLandscape(context);
    return _maybeExpand(
      expanded,
      FilledButton(
        onPressed: onPressed,
        autofocus: autofocus,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: tokens.accent,
          foregroundColor: tokens.accentFg,
          compact: effectiveCompact,
        ),
        child: _buttonChild(label, icon),
      ),
    );
  }
}

/// Secondary bordered button (`surfaceElevated` / `fg` / `accent` border) with
/// `40dp` Portrait/Tablet and `32dp` Landscape height.
class HerdrSecondaryButton extends StatelessWidget {
  const HerdrSecondaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.compact = false,
    this.expanded = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final HerdrIconName? icon;
  final bool compact;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final effectiveCompact = compact || isHerdrLandscape(context);
    return _maybeExpand(
      expanded,
      OutlinedButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: tokens.surfaceElevated,
          foregroundColor: tokens.fg,
          borderColor: tokens.accent,
          compact: effectiveCompact,
        ),
        child: _buttonChild(label, icon),
      ),
    );
  }
}

/// Filled destructive action button (`danger` / `dangerFg`) with `40dp`
/// Portrait/Tablet and `32dp` Landscape height.
class HerdrDangerButton extends StatelessWidget {
  const HerdrDangerButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.compact = false,
    this.expanded = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final HerdrIconName? icon;
  final bool compact;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final effectiveCompact = compact || isHerdrLandscape(context);
    return _maybeExpand(
      expanded,
      FilledButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: tokens.danger,
          foregroundColor: tokens.dangerFg,
          compact: effectiveCompact,
        ),
        child: _buttonChild(label, icon),
      ),
    );
  }
}

/// Outlined destructive action button (`danger` border/fg) with `40dp`
/// Portrait/Tablet and `32dp` Landscape height.
class HerdrDangerOutlineButton extends StatelessWidget {
  const HerdrDangerOutlineButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.compact = false,
    this.expanded = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final HerdrIconName? icon;
  final bool compact;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final effectiveCompact = compact || isHerdrLandscape(context);
    return _maybeExpand(
      expanded,
      OutlinedButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: Colors.transparent,
          foregroundColor: tokens.danger,
          borderColor: tokens.danger,
          compact: effectiveCompact,
        ),
        child: _buttonChild(label, icon),
      ),
    );
  }
}

/// Dashed transparent non-interactive button slot (`FUTURE SPEC` / disabled actions).
class HerdrDisabledButton extends StatelessWidget {
  const HerdrDisabledButton({
    super.key,
    required this.label,
    this.compact = false,
    this.expanded = false,
    this.minHeight,
    this.minWidth,
  });

  final String label;
  final bool compact;
  final bool expanded;
  final double? minHeight;
  final double? minWidth;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final effectiveCompact = compact || isHerdrLandscape(context);
    final resolvedMinHeight = minHeight ?? (effectiveCompact ? 32 : 40);
    final resolvedMinWidth = minWidth ?? 48;
    final padding = effectiveCompact
        ? const EdgeInsets.symmetric(
            horizontal: HerdrSpacing.space10,
            vertical: HerdrSpacing.space6,
          )
        : const EdgeInsets.symmetric(
            horizontal: HerdrSpacing.space12,
            vertical: HerdrSpacing.space8,
          );

    final widget = Semantics(
      button: true,
      enabled: false,
      label: label,
      child: CustomPaint(
        painter: HerdrDashedBorderPainter(color: tokens.borderStrong),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: resolvedMinWidth,
            minHeight: resolvedMinHeight,
          ),
          child: Padding(
            padding: padding,
            child: Center(
              widthFactor: expanded ? null : 1,
              child: ExcludeSemantics(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: (effectiveCompact ? tokens.monoS : tokens.monoM)
                      .copyWith(
                        color: tokens.muted,
                        height: 1.15,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return expanded ? SizedBox(width: double.infinity, child: widget) : widget;
  }
}

class HerdrDashedBorderPainter extends CustomPainter {
  const HerdrDashedBorderPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;

    const dash = 4.0;
    const gap = 3.0;
    const left = 0.5;
    const top = 0.5;
    final right = size.width - 0.5;
    final bottom = size.height - 0.5;

    void drawDashedLine(Offset start, Offset end) {
      final delta = end - start;
      final length = delta.distance;
      if (length <= 0) return;
      final dir = delta / length;
      var pos = 0.0;
      while (pos < length) {
        final segEnd = (pos + dash).clamp(0.0, length);
        canvas.drawLine(start + dir * pos, start + dir * segEnd, paint);
        pos += dash + gap;
      }
    }

    drawDashedLine(const Offset(left, top), Offset(right, top));
    drawDashedLine(Offset(right, top), Offset(right, bottom));
    drawDashedLine(Offset(right, bottom), Offset(left, bottom));
    drawDashedLine(Offset(left, bottom), const Offset(left, top));
  }

  @override
  bool shouldRepaint(HerdrDashedBorderPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Visual variant for [HerdrInlineCliButton].
enum HerdrInlineCliButtonVariant { secondary, accent, danger, dangerOutline }

/// Dense-chrome inline CLI action button (`minHeight: 36dp`, `minWidth: 44dp`
/// default for host rows; `22–24dp` for section/accordion triggers) per `NAV.md` §4.0.
class HerdrInlineCliButton extends StatelessWidget {
  const HerdrInlineCliButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.variant = HerdrInlineCliButtonVariant.secondary,
    this.minHeight = 36,
    this.minWidth = 44,
    this.padding = const EdgeInsets.symmetric(
      horizontal: HerdrSpacing.space8,
      vertical: HerdrSpacing.space4,
    ),
    this.semanticLabel,
    this.icon,
  }) : assert(
         icon == null ||
             icon == HerdrIconName.caretRight ||
             icon == HerdrIconName.caretDown ||
             icon == HerdrIconName.caretUp ||
             icon == HerdrIconName.close ||
             icon == HerdrIconName.openInFull,
         'an arrow inside a text label is a filled caret',
       );

  final String label;
  final VoidCallback? onPressed;
  final HerdrInlineCliButtonVariant variant;
  final double minHeight;
  final double minWidth;
  final EdgeInsetsGeometry padding;
  final String? semanticLabel;

  /// Optional icon after the label (`caret-*` for an arrow, `close`,
  /// `open-in-full`); a button never shows an icon alone.
  final HerdrIconName? icon;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
    );
    final child = ExcludeSemantics(
      excluding: semanticLabel != null,
      child: icon == null
          ? text
          : Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(child: text),
                const SizedBox(width: HerdrSpacing.space4),
                HerdrIcon(icon!),
              ],
            ),
    );

    final Widget button = switch (variant) {
      HerdrInlineCliButtonVariant.accent => FilledButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: tokens.accent,
          foregroundColor: tokens.accentFg,
          compact: true,
          minimumSize: Size(minWidth, minHeight),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          paddingOverride: padding,
        ),
        child: child,
      ),
      HerdrInlineCliButtonVariant.danger => FilledButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: tokens.danger,
          foregroundColor: tokens.dangerFg,
          compact: true,
          minimumSize: Size(minWidth, minHeight),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          paddingOverride: padding,
        ),
        child: child,
      ),
      HerdrInlineCliButtonVariant.dangerOutline => OutlinedButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: Colors.transparent,
          foregroundColor: tokens.danger,
          borderColor: tokens.danger,
          compact: true,
          minimumSize: Size(minWidth, minHeight),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          paddingOverride: padding,
        ),
        child: child,
      ),
      HerdrInlineCliButtonVariant.secondary => OutlinedButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: tokens.surfaceElevated,
          foregroundColor: tokens.fg,
          borderColor: tokens.borderStrong,
          compact: true,
          minimumSize: Size(minWidth, minHeight),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          paddingOverride: padding,
        ),
        child: child,
      ),
    };

    if (semanticLabel == null) return button;
    return MergeSemantics(
      child: Semantics(label: semanticLabel, child: button),
    );
  }
}

/// Topbar cell trigger designed for `HerdrTopBar` (`40dp` / `32dp` compact chrome).
///
/// Selection changes colour and background only: every cell carries the same
/// `border-width-accent` bottom border (transparent unless [active]).
class HerdrTopBarCellButton extends StatelessWidget {
  const HerdrTopBarCellButton({
    super.key,
    required this.label,
    this.onPressed,
    this.dotTone,
    this.active = false,
    this.tone,
    this.compact = false,
    this.showRightBorder = false,
    this.showLeftBorder = false,
    this.semanticLabel,
  });

  final String label;
  final VoidCallback? onPressed;
  final HerdrTone? dotTone;
  final bool active;
  final HerdrTone? tone;
  final bool compact;
  final bool showRightBorder;
  final bool showLeftBorder;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final isDisabled = onPressed == null && !active;

    late final Color bgColor;
    late final Color fgColor;
    if (active) {
      bgColor = tokens.surfaceElevated;
      fgColor = tokens.accent;
    } else if (tone == HerdrTone.accent) {
      bgColor = tokens.accent;
      fgColor = tokens.accentFg;
    } else if (tone == HerdrTone.danger) {
      bgColor = tokens.dangerBg;
      fgColor = tokens.danger;
    } else if (tone == HerdrTone.warn) {
      bgColor = tokens.warnBg;
      fgColor = tokens.warn;
    } else {
      bgColor = Colors.transparent;
      fgColor = tokens.fg;
    }

    final resolvedFg = isDisabled ? tokens.muted : fgColor;
    final height = compact ? 32.0 : 40.0;

    final content = Container(
      height: height,
      constraints: const BoxConstraints(minWidth: 40),
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 9),
      decoration: BoxDecoration(
        color: isDisabled && tone == HerdrTone.accent
            ? tokens.surfaceElevated
            : bgColor,
        border: Border(
          left: showLeftBorder
              ? BorderSide(color: tokens.border)
              : BorderSide.none,
          right: showRightBorder
              ? BorderSide(color: tokens.border)
              : BorderSide.none,
          bottom: BorderSide(
            color: active ? tokens.accent : Colors.transparent,
            width: HerdrSizes.accentRule,
          ),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (dotTone != null) ...[
            Container(
              width: 6,
              height: 6,
              color: tokens.tonePalette(dotTone!).foreground,
            ),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tokens.monoS.copyWith(
                height: 1.0,
                fontWeight: FontWeight.w600,
                color: resolvedFg,
              ),
            ),
          ),
        ],
      ),
    );

    final interactive = onPressed == null
        ? content
        : Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onPressed,
              borderRadius: BorderRadius.circular(tokens.radiusControlCompact),
              child: content,
            ),
          );

    if (semanticLabel == null) return interactive;
    return Semantics(
      button: onPressed != null,
      enabled: onPressed != null,
      label: semanticLabel,
      onTap: onPressed,
      child: ExcludeSemantics(child: interactive),
    );
  }
}

/// Top bar back cell, always the first one: a `chevron-left` [HerdrIcon] (`size
/// l`, 20dp) centered in a square `w-back-button` cell (`40dp`, `32dp`
/// Landscape) with a right rule; no label (`NAV.md` §4.0 *Header cells*).
class HerdrBackButton extends StatelessWidget {
  const HerdrBackButton({
    super.key,
    required this.onPressed,
    this.compact,
    this.semanticLabel = 'Back',
  });

  final VoidCallback? onPressed;
  final bool? compact;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final isCompact = compact ?? isHerdrLandscape(context);
    final side = isCompact
        ? HerdrSizes.backButtonLandscape
        : HerdrSizes.backButton;
    final cell = Container(
      width: side,
      height: side,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: tokens.border)),
      ),
      child: const HerdrIcon(
        HerdrIconName.chevronLeft,
        size: HerdrIconSize.l,
        tone: HerdrIconTone.fg,
      ),
    );
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: semanticLabel,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: Material(
          color: Colors.transparent,
          child: InkWell(onTap: onPressed, child: cell),
        ),
      ),
    );
  }
}

/// Borderless square icon cell of a bar (`w-back-button` wide, Tier 1 high): one
/// `size s` [HerdrIcon] centered, e.g. `more-vert`, `close`, `open-in-full`. The
/// only form of an icon-only button (`NAV.md` §4.0).
class HerdrTopBarIconCell extends StatelessWidget {
  const HerdrTopBarIconCell({
    super.key,
    required this.icon,
    required this.onPressed,
    required this.semanticLabel,
    this.compact,
    this.selected,
    this.tone = HerdrIconTone.fg,
  });

  final HerdrIconName icon;
  final VoidCallback? onPressed;
  final String semanticLabel;
  final bool? compact;
  final bool? selected;
  final HerdrIconTone tone;

  @override
  Widget build(BuildContext context) {
    final isCompact = compact ?? isHerdrLandscape(context);
    final side = isCompact
        ? HerdrSizes.backButtonLandscape
        : HerdrSizes.backButton;
    return Semantics(
      button: true,
      selected: selected,
      enabled: onPressed != null,
      label: semanticLabel,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onPressed,
            child: SizedBox(
              width: side,
              height: side,
              child: Center(
                child: HerdrIcon(
                  icon,
                  tone: switch (selected) {
                    true => HerdrIconTone.accent,
                    false => HerdrIconTone.muted,
                    null => tone,
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Popover trigger of a bar (`ALL HOSTS`, `AGENTS (4)`, `!2`): mono label, **no
/// caret**. Closed = a plain cell on the bar surface; [open] = a tab joined to
/// its sheet (`surfaceElevated`, `borderStrong` side rules, and a bottom border
/// of the same width as the closed cell's that takes the sheet's surface colour,
/// so no rule or underline shows and the label never moves). `tone: danger`
/// tints the cell (`!N` with live blocked Agents). Widest `w-popover-max`.
class HerdrPopoverButton extends StatelessWidget {
  const HerdrPopoverButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.open = false,
    this.tone,
    this.compact,
    this.showRightBorder = true,
    this.semanticLabel,
  }) : assert(tone == null || tone == HerdrTone.danger);

  final String label;
  final VoidCallback? onPressed;
  final bool open;

  /// `null` (plain) or [HerdrTone.danger].
  final HerdrTone? tone;
  final bool? compact;

  /// Right rule of a leading cell; trailing cells pass `false`.
  final bool showRightBorder;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final isCompact = compact ?? isHerdrLandscape(context);
    final height = isCompact ? HerdrSizes.tier1Landscape : HerdrSizes.tier1;
    final isDanger = tone == HerdrTone.danger;
    final bg = open
        ? tokens.surfaceElevated
        : (isDanger ? tokens.dangerBg : Colors.transparent);
    final fg = isDanger ? tokens.danger : tokens.fg;
    final sideColor = open ? tokens.borderStrong : Colors.transparent;

    final cell = Container(
      height: height,
      constraints: const BoxConstraints(
        minWidth: HerdrSizes.backButton,
        maxWidth: HerdrSizes.popoverMax,
      ),
      padding: EdgeInsets.symmetric(
        horizontal: isCompact ? HerdrSpacing.space8 : HerdrSpacing.space10,
      ),
      decoration: BoxDecoration(
        color: bg,
        border: Border(
          left: BorderSide(color: sideColor),
          right: BorderSide(
            color: open
                ? tokens.borderStrong
                : (showRightBorder ? tokens.border : Colors.transparent),
          ),
          bottom: BorderSide(
            color: open ? tokens.surfaceElevated : Colors.transparent,
            width: HerdrSizes.accentRule,
          ),
        ),
      ),
      child: Center(
        widthFactor: 1,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          softWrap: false,
          style: tokens.monoS.copyWith(
            color: fg,
            height: 1.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );

    return Semantics(
      button: true,
      enabled: onPressed != null,
      selected: open,
      label: semanticLabel ?? label,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: Material(
          color: Colors.transparent,
          child: InkWell(onTap: onPressed, child: cell),
        ),
      ),
    );
  }
}

/// Option A two-segment entity switcher bar (`AGENTS (N)` | `SHELLS (M)`)
/// (`40dp` Portrait/Tablet, `32dp` Landscape) per `NAV.md` §4.1.
class HerdrEntitySwitchBar extends StatelessWidget {
  const HerdrEntitySwitchBar({
    super.key,
    required this.leftLabel,
    required this.rightLabel,
    required this.leftActive,
    required this.onSelectLeft,
    required this.onSelectRight,
    this.height,
    this.compact,
    this.leftSemanticLabel,
    this.rightSemanticLabel,
  });

  final String leftLabel;
  final String rightLabel;
  final bool leftActive;
  final VoidCallback onSelectLeft;
  final VoidCallback onSelectRight;
  final double? height;
  final bool? compact;
  final String? leftSemanticLabel;
  final String? rightSemanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final isCompact = compact ?? isHerdrLandscape(context);
    final resolvedHeight = height ?? (isCompact ? 32.0 : 40.0);
    final underlineAlignment = leftActive
        ? AlignmentDirectional.centerStart
        : AlignmentDirectional.centerEnd;
    final underline = FractionallySizedBox(
      widthFactor: 0.5,
      child: SizedBox(
        height: HerdrSizes.accentRule,
        child: ColoredBox(color: tokens.accent),
      ),
    );
    return Container(
      height: resolvedHeight,
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Stack(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _EntitySwitchSegment(
                  label: leftLabel,
                  active: leftActive,
                  showRightBorder: true,
                  semanticLabel: leftSemanticLabel ?? leftLabel,
                  onPressed: onSelectLeft,
                ),
              ),
              Expanded(
                child: _EntitySwitchSegment(
                  label: rightLabel,
                  active: !leftActive,
                  showRightBorder: false,
                  semanticLabel: rightSemanticLabel ?? rightLabel,
                  onPressed: onSelectRight,
                ),
              ),
            ],
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              // A static alignment also settles a running slide when motion is disabled.
              child: reduceMotionOf(context)
                  ? Align(alignment: underlineAlignment, child: underline)
                  : AnimatedAlign(
                      alignment: underlineAlignment,
                      duration: herdrEntitySwitchDuration,
                      curve: herdrEntitySwitchCurve,
                      child: underline,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EntitySwitchSegment extends StatelessWidget {
  const _EntitySwitchSegment({
    required this.label,
    required this.active,
    required this.showRightBorder,
    required this.semanticLabel,
    required this.onPressed,
  });

  final String label;
  final bool active;
  final bool showRightBorder;
  final String semanticLabel;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final bgColor = active ? tokens.surfaceElevated : Colors.transparent;
    final fgColor = active ? tokens.accent : tokens.fg;

    final content = Container(
      padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space8),
      decoration: BoxDecoration(
        border: Border(
          right: showRightBorder
              ? BorderSide(color: tokens.border)
              : BorderSide.none,
          bottom: const BorderSide(
            color: Colors.transparent,
            width: HerdrSizes.accentRule,
          ),
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tokens.monoS.copyWith(
          height: 1.0,
          fontWeight: FontWeight.w600,
          color: fgColor,
        ),
      ),
    );

    return Semantics(
      button: true,
      enabled: true,
      selected: active,
      label: semanticLabel,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: Material(
          color: bgColor,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(tokens.radiusControlCompact),
            child: content,
          ),
        ),
      ),
    );
  }
}

/// Whether an action row keeps its primary on the trailing side (the kit rule
/// in `docs/specs/mockups/kit.js`, "primary action ... is its trailing
/// button"): the accent
/// [HerdrPrimaryButton], when present, is the last button, so no sibling
/// follows it (a second primary included). A row without one has no primary.
bool herdrPrimaryActionIsLast(List<Widget> actions) {
  final i = actions.indexWhere((a) => a is HerdrPrimaryButton);
  return i < 0 || i == actions.length - 1;
}

/// Shared `0px` CLI footer action grid (`12×14dp` Portrait/Tablet, `10×14dp`
/// Landscape) rendering up to 4 buttons in a 2-column grid where an odd
/// trailing button spans full width (`NAV.md` §4.0).
class HerdrFooterBar extends StatelessWidget {
  const HerdrFooterBar({
    super.key,
    required this.actions,
    this.maxContentWidth,
    this.topBorder = true,
    this.safeAreaBottom = true,
    this.compact,
  }) : assert(actions.length <= 4);

  final List<Widget> actions;
  final double? maxContentWidth;
  final bool topBorder;
  final bool safeAreaBottom;
  final bool? compact;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();
    assert(
      herdrPrimaryActionIsLast(actions),
      'HerdrFooterBar: the primary action must be the last button',
    );
    final tokens = context.herdrTheme;
    final isCompact = compact ?? isHerdrLandscape(context);

    final rows = <Widget>[];
    for (var i = 0; i < actions.length; i += 2) {
      final hasSecond = i + 1 < actions.length;
      if (i > 0) {
        rows.add(const SizedBox(height: HerdrSpacing.space8));
      }
      rows.add(
        Row(
          children: [
            Expanded(child: actions[i]),
            if (hasSecond) ...[
              const SizedBox(width: HerdrSpacing.space8),
              Expanded(child: actions[i + 1]),
            ],
          ],
        ),
      );
    }

    Widget grid = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );

    if (maxContentWidth != null) {
      grid = Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxContentWidth!),
          child: grid,
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        border: topBorder
            ? Border(top: BorderSide(color: tokens.border))
            : null,
      ),
      child: SafeArea(
        top: false,
        bottom: safeAreaBottom,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: HerdrSpacing.space14,
            vertical: isCompact ? HerdrSpacing.space10 : HerdrSpacing.space12,
          ),
          child: grid,
        ),
      ),
    );
  }
}
