import 'package:material_ui/material_ui.dart';

import 'herdr_theme.dart';

ButtonStyle _sharedButtonStyle({
  required HerdrThemeTokens tokens,
  required Color backgroundColor,
  required Color foregroundColor,
  Color? borderColor,
  required bool compact,
}) {
  final radius = compact ? tokens.radiusControlCompact : tokens.radiusControl;
  final padding = compact
      ? const EdgeInsets.symmetric(
          horizontal: HerdrSpacing.space12,
          vertical: HerdrSpacing.space8,
        )
      : const EdgeInsets.symmetric(
          horizontal: HerdrSpacing.space14,
          vertical: HerdrSpacing.space10,
        );

  return ButtonStyle(
    minimumSize: const WidgetStatePropertyAll<Size>(Size(48, 48)),
    tapTargetSize: MaterialTapTargetSize.padded,
    visualDensity: VisualDensity.standard,
    padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(padding),
    backgroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
      if (states.contains(WidgetState.disabled)) {
        return backgroundColor.withValues(alpha: 0.45);
      }
      return backgroundColor;
    }),
    foregroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
      if (states.contains(WidgetState.disabled)) {
        return foregroundColor.withValues(alpha: 0.55);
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
    side: borderColor == null
        ? null
        : WidgetStateProperty.resolveWith<BorderSide>((states) {
            final resolved = states.contains(WidgetState.disabled)
                ? borderColor.withValues(alpha: 0.45)
                : borderColor;
            return BorderSide(color: resolved);
          }),
    shape: WidgetStatePropertyAll<OutlinedBorder>(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
    ),
    textStyle: WidgetStatePropertyAll<TextStyle>(
      TextStyle(fontSize: compact ? 12 : 14, fontWeight: FontWeight.w600),
    ),
    elevation: const WidgetStatePropertyAll<double>(0),
  );
}

Widget _buttonChild(String label, IconData? icon) {
  if (icon == null) {
    return Text(label, textAlign: TextAlign.center);
  }
  return Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Icon(icon, size: 18),
      const SizedBox(width: HerdrSpacing.space6),
      Flexible(child: Text(label, textAlign: TextAlign.center)),
    ],
  );
}

Widget _maybeExpand(bool expanded, Widget child) {
  return expanded ? SizedBox(width: double.infinity, child: child) : child;
}

/// Primary CTA filled button (`accent` / `accentFg`) with `>= 48x48dp` target.
class HerdrPrimaryButton extends StatelessWidget {
  const HerdrPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.compact = false,
    this.expanded = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool compact;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return _maybeExpand(
      expanded,
      FilledButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: tokens.accent,
          foregroundColor: tokens.accentFg,
          compact: compact,
        ),
        child: _buttonChild(label, icon),
      ),
    );
  }
}

/// Secondary bordered button (`surfaceElevated` / `fg`) with `>= 48x48dp` target.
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
  final IconData? icon;
  final bool compact;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return _maybeExpand(
      expanded,
      OutlinedButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: tokens.surfaceElevated,
          foregroundColor: tokens.fg,
          borderColor: tokens.border,
          compact: compact,
        ),
        child: _buttonChild(label, icon),
      ),
    );
  }
}

/// Filled destructive action button (`danger` / `dangerFg`) with `>= 48x48dp` target.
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
  final IconData? icon;
  final bool compact;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return _maybeExpand(
      expanded,
      FilledButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: tokens.danger,
          foregroundColor: tokens.dangerFg,
          compact: compact,
        ),
        child: _buttonChild(label, icon),
      ),
    );
  }
}

/// Outlined destructive action button (`danger` border/fg) with `>= 48x48dp` target.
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
  final IconData? icon;
  final bool compact;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return _maybeExpand(
      expanded,
      OutlinedButton(
        onPressed: onPressed,
        style: _sharedButtonStyle(
          tokens: tokens,
          backgroundColor: Colors.transparent,
          foregroundColor: tokens.danger,
          borderColor: tokens.danger,
          compact: compact,
        ),
        child: _buttonChild(label, icon),
      ),
    );
  }
}

/// Bordered icon button guaranteed `>= 48x48dp` hit target.
class HerdrIconButton extends StatelessWidget {
  const HerdrIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.semanticLabel,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final button = IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon, size: 20, semanticLabel: semanticLabel),
      style: IconButton.styleFrom(
        minimumSize: const Size(48, 48),
        tapTargetSize: MaterialTapTargetSize.padded,
        visualDensity: VisualDensity.standard,
        backgroundColor: tokens.surfaceElevated,
        foregroundColor: tokens.fg,
        disabledBackgroundColor: tokens.surfaceElevated.withValues(alpha: 0.45),
        disabledForegroundColor: tokens.muted.withValues(alpha: 0.55),
        side: BorderSide(color: tokens.border),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusControl),
        ),
      ),
    );
    return button;
  }
}
