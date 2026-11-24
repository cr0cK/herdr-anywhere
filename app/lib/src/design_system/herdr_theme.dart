import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

/// Semantic status tone shared across pills, banners, and modals.
enum HerdrTone { ok, warn, danger, neutral }

/// Canonical spacing scale (logical pixels) for Herdr UI layouts.
abstract final class HerdrSpacing {
  static const double space4 = 4;
  static const double space6 = 6;
  static const double space8 = 8;
  static const double space10 = 10;
  static const double space12 = 12;
  static const double space14 = 14;
  static const double space16 = 16;
  static const double space20 = 20;
}

/// Typed design-system tokens registered via `ThemeExtension<HerdrThemeTokens>`.
@immutable
class HerdrThemeTokens extends ThemeExtension<HerdrThemeTokens> {
  const HerdrThemeTokens({
    required this.bg,
    required this.surface,
    required this.surfaceElevated,
    required this.fg,
    required this.muted,
    required this.border,
    required this.accent,
    required this.accentFg,
    required this.ok,
    required this.okBg,
    required this.warn,
    required this.warnBg,
    required this.danger,
    required this.dangerFg,
    required this.dangerBg,
    required this.neutralBg,
    required this.radiusCard,
    required this.radiusBanner,
    required this.radiusControl,
    required this.radiusControlCompact,
    required this.radiusModal,
    required this.radiusPill,
    required this.monoBody,
    required this.monoBox,
  });

  factory HerdrThemeTokens.dark() {
    const fg = Color(0xFFE6EDF3);
    const monoBase = TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: <String>[
        'SF Mono',
        'Menlo',
        'Roboto Mono',
        'Courier New',
      ],
      fontSize: 12,
      height: 1.45,
      color: fg,
    );
    return const HerdrThemeTokens(
      bg: Color(0xFF0B1118),
      surface: Color(0xFF131D29),
      surfaceElevated: Color(0xFF1A2636),
      fg: fg,
      muted: Color(0xFF8B9BAB),
      border: Color(0xFF263547),
      accent: Color(0xFF14B8A6),
      accentFg: Color(0xFF042F2E),
      ok: Color(0xFF22C55E),
      okBg: Color(0x1F22C55E),
      warn: Color(0xFFF59E0B),
      warnBg: Color(0x1FF59E0B),
      danger: Color(0xFFF05252),
      dangerFg: Color(0xFF140505),
      dangerBg: Color(0x1FF05252),
      neutralBg: Color(0x2464748B),
      radiusCard: 14,
      radiusBanner: 12,
      radiusControl: 10,
      radiusControlCompact: 8,
      radiusModal: 18,
      radiusPill: 999,
      monoBody: monoBase,
      monoBox: monoBase,
    );
  }

  factory HerdrThemeTokens.light() {
    const fg = Color(0xFF14202B);
    const monoBase = TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: <String>[
        'SF Mono',
        'Menlo',
        'Roboto Mono',
        'Courier New',
      ],
      fontSize: 12,
      height: 1.45,
      color: fg,
    );
    return const HerdrThemeTokens(
      bg: Color(0xFFF3F6FA),
      surface: Color(0xFFFFFFFF),
      surfaceElevated: Color(0xFFF8FAFC),
      fg: fg,
      muted: Color(0xFF526273),
      border: Color(0xFFD4DDE7),
      accent: Color(0xFF0F766E),
      accentFg: Color(0xFFFFFFFF),
      ok: Color(0xFF15803D),
      okBg: Color(0x1A16A34A),
      warn: Color(0xFFB45309),
      warnBg: Color(0x1AD97706),
      danger: Color(0xFFC81E1E),
      dangerFg: Color(0xFFFFFFFF),
      dangerBg: Color(0x1ADC2626),
      neutralBg: Color(0x1A64748B),
      radiusCard: 14,
      radiusBanner: 12,
      radiusControl: 10,
      radiusControlCompact: 8,
      radiusModal: 18,
      radiusPill: 999,
      monoBody: monoBase,
      monoBox: monoBase,
    );
  }

  final Color bg;
  final Color surface;
  final Color surfaceElevated;
  final Color fg;
  final Color muted;
  final Color border;
  final Color accent;
  final Color accentFg;
  final Color ok;
  final Color okBg;
  final Color warn;
  final Color warnBg;
  final Color danger;
  final Color dangerFg;
  final Color dangerBg;
  final Color neutralBg;

  final double radiusCard;
  final double radiusBanner;
  final double radiusControl;
  final double radiusControlCompact;
  final double radiusModal;
  final double radiusPill;

  final TextStyle monoBody;
  final TextStyle monoBox;

  /// Resolves foreground, background, and border colors for a semantic [HerdrTone].
  ({Color foreground, Color background, Color border}) tonePalette(
    HerdrTone tone,
  ) {
    return switch (tone) {
      HerdrTone.ok => (foreground: ok, background: okBg, border: ok),
      HerdrTone.warn => (foreground: warn, background: warnBg, border: warn),
      HerdrTone.danger => (
        foreground: danger,
        background: dangerBg,
        border: danger,
      ),
      HerdrTone.neutral => (
        foreground: muted,
        background: neutralBg,
        border: border,
      ),
    };
  }

  @override
  HerdrThemeTokens copyWith({
    Color? bg,
    Color? surface,
    Color? surfaceElevated,
    Color? fg,
    Color? muted,
    Color? border,
    Color? accent,
    Color? accentFg,
    Color? ok,
    Color? okBg,
    Color? warn,
    Color? warnBg,
    Color? danger,
    Color? dangerFg,
    Color? dangerBg,
    Color? neutralBg,
    double? radiusCard,
    double? radiusBanner,
    double? radiusControl,
    double? radiusControlCompact,
    double? radiusModal,
    double? radiusPill,
    TextStyle? monoBody,
    TextStyle? monoBox,
  }) {
    return HerdrThemeTokens(
      bg: bg ?? this.bg,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      fg: fg ?? this.fg,
      muted: muted ?? this.muted,
      border: border ?? this.border,
      accent: accent ?? this.accent,
      accentFg: accentFg ?? this.accentFg,
      ok: ok ?? this.ok,
      okBg: okBg ?? this.okBg,
      warn: warn ?? this.warn,
      warnBg: warnBg ?? this.warnBg,
      danger: danger ?? this.danger,
      dangerFg: dangerFg ?? this.dangerFg,
      dangerBg: dangerBg ?? this.dangerBg,
      neutralBg: neutralBg ?? this.neutralBg,
      radiusCard: radiusCard ?? this.radiusCard,
      radiusBanner: radiusBanner ?? this.radiusBanner,
      radiusControl: radiusControl ?? this.radiusControl,
      radiusControlCompact: radiusControlCompact ?? this.radiusControlCompact,
      radiusModal: radiusModal ?? this.radiusModal,
      radiusPill: radiusPill ?? this.radiusPill,
      monoBody: monoBody ?? this.monoBody,
      monoBox: monoBox ?? this.monoBox,
    );
  }

  @override
  HerdrThemeTokens lerp(ThemeExtension<HerdrThemeTokens>? other, double t) {
    if (other is! HerdrThemeTokens) return this;
    return HerdrThemeTokens(
      bg: Color.lerp(bg, other.bg, t) ?? bg,
      surface: Color.lerp(surface, other.surface, t) ?? surface,
      surfaceElevated:
          Color.lerp(surfaceElevated, other.surfaceElevated, t) ??
          surfaceElevated,
      fg: Color.lerp(fg, other.fg, t) ?? fg,
      muted: Color.lerp(muted, other.muted, t) ?? muted,
      border: Color.lerp(border, other.border, t) ?? border,
      accent: Color.lerp(accent, other.accent, t) ?? accent,
      accentFg: Color.lerp(accentFg, other.accentFg, t) ?? accentFg,
      ok: Color.lerp(ok, other.ok, t) ?? ok,
      okBg: Color.lerp(okBg, other.okBg, t) ?? okBg,
      warn: Color.lerp(warn, other.warn, t) ?? warn,
      warnBg: Color.lerp(warnBg, other.warnBg, t) ?? warnBg,
      danger: Color.lerp(danger, other.danger, t) ?? danger,
      dangerFg: Color.lerp(dangerFg, other.dangerFg, t) ?? dangerFg,
      dangerBg: Color.lerp(dangerBg, other.dangerBg, t) ?? dangerBg,
      neutralBg: Color.lerp(neutralBg, other.neutralBg, t) ?? neutralBg,
      radiusCard: lerpDouble(radiusCard, other.radiusCard, t) ?? radiusCard,
      radiusBanner:
          lerpDouble(radiusBanner, other.radiusBanner, t) ?? radiusBanner,
      radiusControl:
          lerpDouble(radiusControl, other.radiusControl, t) ?? radiusControl,
      radiusControlCompact:
          lerpDouble(radiusControlCompact, other.radiusControlCompact, t) ??
          radiusControlCompact,
      radiusModal: lerpDouble(radiusModal, other.radiusModal, t) ?? radiusModal,
      radiusPill: lerpDouble(radiusPill, other.radiusPill, t) ?? radiusPill,
      monoBody: TextStyle.lerp(monoBody, other.monoBody, t) ?? monoBody,
      monoBox: TextStyle.lerp(monoBox, other.monoBox, t) ?? monoBox,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is HerdrThemeTokens &&
        other.bg == bg &&
        other.surface == surface &&
        other.surfaceElevated == surfaceElevated &&
        other.fg == fg &&
        other.muted == muted &&
        other.border == border &&
        other.accent == accent &&
        other.accentFg == accentFg &&
        other.ok == ok &&
        other.okBg == okBg &&
        other.warn == warn &&
        other.warnBg == warnBg &&
        other.danger == danger &&
        other.dangerFg == dangerFg &&
        other.dangerBg == dangerBg &&
        other.neutralBg == neutralBg &&
        other.radiusCard == radiusCard &&
        other.radiusBanner == radiusBanner &&
        other.radiusControl == radiusControl &&
        other.radiusControlCompact == radiusControlCompact &&
        other.radiusModal == radiusModal &&
        other.radiusPill == radiusPill &&
        other.monoBody == monoBody &&
        other.monoBox == monoBox;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    bg,
    surface,
    surfaceElevated,
    fg,
    muted,
    border,
    accent,
    accentFg,
    ok,
    okBg,
    warn,
    warnBg,
    danger,
    dangerFg,
    dangerBg,
    neutralBg,
    radiusCard,
    radiusBanner,
    radiusControl,
    radiusControlCompact,
    radiusModal,
    radiusPill,
    monoBody,
    monoBox,
  ]);
}

/// Central ThemeData builders for Dark and Light modes.
abstract final class HerdrTheme {
  static ThemeData dark() =>
      _buildTheme(Brightness.dark, HerdrThemeTokens.dark());

  static ThemeData light() =>
      _buildTheme(Brightness.light, HerdrThemeTokens.light());

  static ThemeData _buildTheme(Brightness brightness, HerdrThemeTokens tokens) {
    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: tokens.accent,
      onPrimary: tokens.accentFg,
      secondary: tokens.surfaceElevated,
      onSecondary: tokens.fg,
      error: tokens.danger,
      onError: tokens.dangerFg,
      surface: tokens.surface,
      onSurface: tokens.fg,
      surfaceContainerHighest: tokens.surfaceElevated,
      onSurfaceVariant: tokens.muted,
      outline: tokens.border,
      outlineVariant: tokens.border,
    );

    final baseTextTheme =
        (brightness == Brightness.dark
                ? Typography.material2021().white
                : Typography.material2021().black)
            .apply(bodyColor: tokens.fg, displayColor: tokens.fg);

    return ThemeData(
      useMaterial3: true,
      visualDensity: VisualDensity.standard,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: tokens.bg,
      canvasColor: tokens.bg,
      dividerColor: tokens.border,
      iconTheme: IconThemeData(color: tokens.fg),
      textTheme: baseTextTheme,
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: tokens.accent,
        selectionColor: tokens.accent.withValues(alpha: 0.28),
        selectionHandleColor: tokens.accent,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: tokens.surface,
        foregroundColor: tokens.fg,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: tokens.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusModal),
          side: BorderSide(color: tokens.border),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: tokens.border,
        thickness: 1,
        space: 1,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: tokens.accent),
      extensions: <ThemeExtension<dynamic>>[tokens],
    );
  }
}

/// Typed `BuildContext` lookup for [HerdrThemeTokens].
extension HerdrThemeContext on BuildContext {
  HerdrThemeTokens get herdrTheme {
    final tokens = Theme.of(this).extension<HerdrThemeTokens>();
    if (tokens == null) {
      throw StateError(
        'HerdrThemeTokens is missing from ThemeData.extensions. '
        'Configure MaterialApp with HerdrTheme.light() / HerdrTheme.dark().',
      );
    }
    return tokens;
  }
}
