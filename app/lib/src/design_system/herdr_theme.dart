import 'dart:ui' show FontFeature, lerpDouble;

import 'package:material_ui/material_ui.dart';

import 'herdr_ansi_palette.dart';

const terminalLineHeight = 1.32;

/// Semantic status tone shared across pills, chips, rows, banners, and modals.
enum HerdrTone { ok, warn, danger, accent, neutral }

/// Canonical spacing scale (logical pixels) for Herdr UI layouts.
abstract final class HerdrSpacing {
  static const double space2 = 2;
  static const double space4 = 4;
  static const double space6 = 6;
  static const double space8 = 8;
  static const double space10 = 10;
  static const double space12 = 12;
  static const double space14 = 14;
  static const double space16 = 16;
  static const double space20 = 20;
}

/// Bundled offline font family names registered in `app/pubspec.yaml`.
abstract final class HerdrTypography {
  static const String uiFamily = 'Inter';
  static const String monoFamily = 'JetBrains Mono';
  static const List<FontFeature> disableLigatures = <FontFeature>[
    FontFeature.disable('liga'),
    FontFeature.disable('calt'),
  ];

  /// `font-size-s` (meta), `font-size-m` (body) and `font-size-l` (card and
  /// modal titles): the only three text sizes of the app (`NAV.md` §4.0).
  static const double sizeS = 11;
  static const double sizeM = 13;
  static const double sizeL = 15;

  /// `ls-bar-title`: letter-spacing of the screen title.
  static const double barTitleLetterSpacing = 0.46;
}

/// Layout tokens added by `NAV-P7` (`NAV.md` §4.0, kit tokens of the same name).
abstract final class HerdrSizes {
  /// `size-icon-s`: every icon (and `size-agent-icon`).
  static const double iconS = 16;

  /// `size-icon-l`: the back chevron only.
  static const double iconL = 20;

  /// Tier 1 chrome height (`h-tier1-portrait` / `h-tier1-landscape`).
  static const double tier1 = 40;
  static const double tier1Landscape = 32;

  /// `w-back-button` / `w-back-button-landscape`: the square cells of a top bar.
  static const double backButton = 40;
  static const double backButtonLandscape = 32;

  /// `w-popover-max`: widest popover tab.
  static const double popoverMax = 164;

  /// `w-bar-title-inset`: width reserved on both sides of a centered title
  /// (`220` for the Landscape pane title).
  static const double barTitleInset = 88;
  static const double barTitleInsetLandscape = 220;

  /// `h-inline-preview-max`: tallest inline pane preview.
  static const double inlinePreviewMax = 220;

  /// `border-width-accent`: the bottom rule every option of a selectable
  /// control carries (transparent while unselected).
  static const double accentRule = 2;
}

/// Global [MaterialScrollBehavior] hiding native scrollbars per `NAV.md` §4.0.
class HerdrScrollBehavior extends MaterialScrollBehavior {
  const HerdrScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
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
    required this.borderStrong,
    required this.accent,
    required this.accentFg,
    required this.accBg,
    required this.ok,
    required this.okBg,
    required this.warn,
    required this.warnBg,
    required this.danger,
    required this.dangerFg,
    required this.dangerBg,
    required this.neutralBg,
    required this.selBg,
    required this.radiusCard,
    required this.radiusBanner,
    required this.radiusControl,
    required this.radiusControlCompact,
    required this.radiusModal,
    required this.radiusPill,
    required this.textS,
    required this.textM,
    required this.textL,
    required this.monoS,
    required this.monoM,
    required this.monoL,
  });

  factory HerdrThemeTokens.dark() {
    const fg = Color(0xFFE6EDF3);
    return const HerdrThemeTokens(
      bg: Color(0xFF090D12),
      surface: Color(0xFF0F151D),
      surfaceElevated: Color(0xFF161F2B),
      fg: fg,
      muted: Color(0xFF9FB0C3),
      border: Color(0xFF243040),
      borderStrong: Color(0xFF3A4F66),
      accent: Color(0xFF14B8A6),
      accentFg: Color(0xFF042F2E),
      accBg: Color(0x1C14B8A6),
      ok: Color(0xFF22C55E),
      okBg: Color(0x1C22C55E),
      warn: Color(0xFFF59E0B),
      warnBg: Color(0x1CF59E0B),
      danger: Color(0xFFF87171),
      dangerFg: Color(0xFF140505),
      dangerBg: Color(0x1FF05252),
      neutralBg: Color(0x2064748B),
      selBg: Color(0x2014B8A6),
      radiusCard: 0,
      radiusBanner: 0,
      radiusControl: 0,
      radiusControlCompact: 0,
      radiusModal: 0,
      radiusPill: 0,
      textS: _textS,
      textM: _textM,
      textL: _textL,
      monoS: _monoS,
      monoM: _monoM,
      monoL: _monoL,
    );
  }

  factory HerdrThemeTokens.light() {
    const fg = Color(0xFF111827);
    return const HerdrThemeTokens(
      bg: Color(0xFFF2F4F7),
      surface: Color(0xFFFFFFFF),
      surfaceElevated: Color(0xFFF6F8FA),
      fg: fg,
      muted: Color(0xFF4B5563),
      border: Color(0xFFCBD5E1),
      borderStrong: Color(0xFF94A3B8),
      accent: Color(0xFF115E59),
      accentFg: Color(0xFFFFFFFF),
      accBg: Color(0x160F766E),
      ok: Color(0xFF14532D),
      okBg: Color(0x1816A34A),
      warn: Color(0xFF92400E),
      warnBg: Color(0x18D97706),
      danger: Color(0xFFB91C1C),
      dangerFg: Color(0xFFFFFFFF),
      dangerBg: Color(0x18DC2626),
      neutralBg: Color(0x1864748B),
      selBg: Color(0x160F766E),
      radiusCard: 0,
      radiusBanner: 0,
      radiusControl: 0,
      radiusControlCompact: 0,
      radiusModal: 0,
      radiusPill: 0,
      textS: _textS,
      textM: _textM,
      textL: _textL,
      monoS: _monoS,
      monoM: _monoM,
      monoL: _monoL,
    );
  }

  final Color bg;
  final Color surface;
  final Color surfaceElevated;
  final Color fg;
  final Color muted;
  final Color border;
  final Color borderStrong;
  final Color accent;
  final Color accentFg;
  final Color accBg;
  final Color ok;
  final Color okBg;
  final Color warn;
  final Color warnBg;
  final Color danger;
  final Color dangerFg;
  final Color dangerBg;
  final Color neutralBg;
  final Color selBg;

  final double radiusCard;
  final double radiusBanner;
  final double radiusControl;
  final double radiusControlCompact;
  final double radiusModal;
  final double radiusPill;

  /// The three text sizes (`font-size-s|m|l`, 11 / 13 / 15, Inter) and their
  /// monospace variants (JetBrains Mono). Colour, weight, height and
  /// letter-spacing are set with `copyWith` at the use site; no other
  /// `TextStyle` field exists.
  final TextStyle textS;
  final TextStyle textM;
  final TextStyle textL;
  final TextStyle monoS;
  final TextStyle monoM;
  final TextStyle monoL;

  /// Body monospace style (`text-mono-body`: `font-size-m`).
  TextStyle get monoBody => monoM.copyWith(color: fg, height: 1.45);

  /// Selectable monospace box style (fingerprints, URLs).
  TextStyle get monoBox => monoM.copyWith(color: fg, height: 1.45);

  /// `text-bar-title`: `font-size-m` bold mono with `ls-bar-title`.
  TextStyle get textBarTitle => monoM.copyWith(
    fontWeight: FontWeight.w700,
    letterSpacing: HerdrTypography.barTitleLetterSpacing,
  );

  /// The muted host line of a workspace top bar.
  TextStyle get textAppbarSubtitle =>
      monoS.copyWith(color: muted, fontWeight: FontWeight.w400, height: 1.2);

  /// `text-terminal`: `font-size-s` regular mono, line-height `1.4`.
  TextStyle get textTerminal =>
      monoS.copyWith(fontWeight: FontWeight.w400, height: 1.4);

  /// `text-terminal-meta`: `font-size-s` regular mono, line-height `1.35`.
  TextStyle get textTerminalMeta =>
      monoS.copyWith(fontWeight: FontWeight.w400, height: 1.35);

  /// `x-text` `inherit-dim`: a span that continues the surrounding style in `muted`.
  TextSpan dimSpan(String text) => TextSpan(
    text: text,
    style: TextStyle(color: muted),
  );

  /// `x-text` `inherit-accent`: a span that continues the surrounding style in `accent`.
  TextSpan accentSpan(String text) => TextSpan(
    text: text,
    style: TextStyle(color: accent),
  );

  /// `x-text` `inherit-danger`: a span that continues the surrounding style in `danger`.
  TextSpan dangerSpan(String text) => TextSpan(
    text: text,
    style: TextStyle(color: danger),
  );

  // The only font-size definitions of the app (`font-size-s|m|l`). Colour is
  // applied at the use site (or by the theme's text theme), never baked in.
  static const TextStyle _textS = TextStyle(
    fontFamily: HerdrTypography.uiFamily,
    fontSize: HerdrTypography.sizeS,
    height: 1.3,
    leadingDistribution: TextLeadingDistribution.even,
  );
  static const TextStyle _textM = TextStyle(
    fontFamily: HerdrTypography.uiFamily,
    fontSize: HerdrTypography.sizeM,
    height: 1.3,
    leadingDistribution: TextLeadingDistribution.even,
  );
  static const TextStyle _textL = TextStyle(
    fontFamily: HerdrTypography.uiFamily,
    fontSize: HerdrTypography.sizeL,
    height: 1.3,
    leadingDistribution: TextLeadingDistribution.even,
  );
  static const TextStyle _monoS = TextStyle(
    fontFamily: HerdrTypography.monoFamily,
    fontFeatures: HerdrTypography.disableLigatures,
    fontSize: HerdrTypography.sizeS,
    height: 1.3,
    leadingDistribution: TextLeadingDistribution.even,
  );
  static const TextStyle _monoM = TextStyle(
    fontFamily: HerdrTypography.monoFamily,
    fontFeatures: HerdrTypography.disableLigatures,
    fontSize: HerdrTypography.sizeM,
    height: 1.3,
    leadingDistribution: TextLeadingDistribution.even,
  );
  static const TextStyle _monoL = TextStyle(
    fontFamily: HerdrTypography.monoFamily,
    fontFeatures: HerdrTypography.disableLigatures,
    fontSize: HerdrTypography.sizeL,
    height: 1.3,
    leadingDistribution: TextLeadingDistribution.even,
  );

  TextStyle terminalCells(double size) => _monoS
      .copyWith(
        height: terminalLineHeight,
        letterSpacing: 0,
        color: HerdrAnsiPalette.fg,
      )
      .apply(fontSizeFactor: size / HerdrTypography.sizeS);

  /// Composited background for a selected row (`selBg` blended over `surface`).
  Color get selectedRowSurface => Color.alphaBlend(selBg, surface);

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
      HerdrTone.accent => (
        foreground: accent,
        background: accBg,
        border: accent,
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
    Color? borderStrong,
    Color? accent,
    Color? accentFg,
    Color? accBg,
    Color? ok,
    Color? okBg,
    Color? warn,
    Color? warnBg,
    Color? danger,
    Color? dangerFg,
    Color? dangerBg,
    Color? neutralBg,
    Color? selBg,
    double? radiusCard,
    double? radiusBanner,
    double? radiusControl,
    double? radiusControlCompact,
    double? radiusModal,
    double? radiusPill,
    TextStyle? textS,
    TextStyle? textM,
    TextStyle? textL,
    TextStyle? monoS,
    TextStyle? monoM,
    TextStyle? monoL,
  }) {
    return HerdrThemeTokens(
      bg: bg ?? this.bg,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      fg: fg ?? this.fg,
      muted: muted ?? this.muted,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      accent: accent ?? this.accent,
      accentFg: accentFg ?? this.accentFg,
      accBg: accBg ?? this.accBg,
      ok: ok ?? this.ok,
      okBg: okBg ?? this.okBg,
      warn: warn ?? this.warn,
      warnBg: warnBg ?? this.warnBg,
      danger: danger ?? this.danger,
      dangerFg: dangerFg ?? this.dangerFg,
      dangerBg: dangerBg ?? this.dangerBg,
      neutralBg: neutralBg ?? this.neutralBg,
      selBg: selBg ?? this.selBg,
      radiusCard: radiusCard ?? this.radiusCard,
      radiusBanner: radiusBanner ?? this.radiusBanner,
      radiusControl: radiusControl ?? this.radiusControl,
      radiusControlCompact: radiusControlCompact ?? this.radiusControlCompact,
      radiusModal: radiusModal ?? this.radiusModal,
      radiusPill: radiusPill ?? this.radiusPill,
      textS: textS ?? this.textS,
      textM: textM ?? this.textM,
      textL: textL ?? this.textL,
      monoS: monoS ?? this.monoS,
      monoM: monoM ?? this.monoM,
      monoL: monoL ?? this.monoL,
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
      borderStrong:
          Color.lerp(borderStrong, other.borderStrong, t) ?? borderStrong,
      accent: Color.lerp(accent, other.accent, t) ?? accent,
      accentFg: Color.lerp(accentFg, other.accentFg, t) ?? accentFg,
      accBg: Color.lerp(accBg, other.accBg, t) ?? accBg,
      ok: Color.lerp(ok, other.ok, t) ?? ok,
      okBg: Color.lerp(okBg, other.okBg, t) ?? okBg,
      warn: Color.lerp(warn, other.warn, t) ?? warn,
      warnBg: Color.lerp(warnBg, other.warnBg, t) ?? warnBg,
      danger: Color.lerp(danger, other.danger, t) ?? danger,
      dangerFg: Color.lerp(dangerFg, other.dangerFg, t) ?? dangerFg,
      dangerBg: Color.lerp(dangerBg, other.dangerBg, t) ?? dangerBg,
      neutralBg: Color.lerp(neutralBg, other.neutralBg, t) ?? neutralBg,
      selBg: Color.lerp(selBg, other.selBg, t) ?? selBg,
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
      textS: TextStyle.lerp(textS, other.textS, t) ?? textS,
      textM: TextStyle.lerp(textM, other.textM, t) ?? textM,
      textL: TextStyle.lerp(textL, other.textL, t) ?? textL,
      monoS: TextStyle.lerp(monoS, other.monoS, t) ?? monoS,
      monoM: TextStyle.lerp(monoM, other.monoM, t) ?? monoM,
      monoL: TextStyle.lerp(monoL, other.monoL, t) ?? monoL,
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
        other.borderStrong == borderStrong &&
        other.accent == accent &&
        other.accentFg == accentFg &&
        other.accBg == accBg &&
        other.ok == ok &&
        other.okBg == okBg &&
        other.warn == warn &&
        other.warnBg == warnBg &&
        other.danger == danger &&
        other.dangerFg == dangerFg &&
        other.dangerBg == dangerBg &&
        other.neutralBg == neutralBg &&
        other.selBg == selBg &&
        other.radiusCard == radiusCard &&
        other.radiusBanner == radiusBanner &&
        other.radiusControl == radiusControl &&
        other.radiusControlCompact == radiusControlCompact &&
        other.radiusModal == radiusModal &&
        other.radiusPill == radiusPill &&
        other.textS == textS &&
        other.textM == textM &&
        other.textL == textL &&
        other.monoS == monoS &&
        other.monoM == monoM &&
        other.monoL == monoL;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    bg,
    surface,
    surfaceElevated,
    fg,
    muted,
    border,
    borderStrong,
    accent,
    accentFg,
    accBg,
    ok,
    okBg,
    warn,
    warnBg,
    danger,
    dangerFg,
    dangerBg,
    neutralBg,
    selBg,
    radiusCard,
    radiusBanner,
    radiusControl,
    radiusControlCompact,
    radiusModal,
    radiusPill,
    textS,
    textM,
    textL,
    monoS,
    monoM,
    monoL,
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

    // Every default Material text slot maps onto the three-size scale.
    final baseTextTheme = TextTheme(
      displayLarge: tokens.textL,
      displayMedium: tokens.textL,
      displaySmall: tokens.textL,
      headlineLarge: tokens.textL,
      headlineMedium: tokens.textL,
      headlineSmall: tokens.textL,
      titleLarge: tokens.textL,
      titleMedium: tokens.textM,
      titleSmall: tokens.textM,
      bodyLarge: tokens.textM,
      bodyMedium: tokens.textM,
      bodySmall: tokens.textS,
      labelLarge: tokens.textM,
      labelMedium: tokens.textS,
      labelSmall: tokens.textS,
    ).apply(bodyColor: tokens.fg, displayColor: tokens.fg);

    return ThemeData(
      useMaterial3: true,
      visualDensity: VisualDensity.standard,
      brightness: brightness,
      fontFamily: HerdrTypography.uiFamily,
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
      scrollbarTheme: const ScrollbarThemeData(
        thickness: WidgetStatePropertyAll<double>(0),
        thumbVisibility: WidgetStatePropertyAll<bool>(false),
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

/// Whether the viewport matches Herdr's Landscape density tier (`NAV.md` §4.0).
bool isHerdrLandscape(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width >= 600 && size.height < 500;
}

/// Strut matching [style] so a label's line box has the style's exact height
/// and leading is split evenly, centering it in a fixed-height cell as CSS
/// `line-height` does (`NAV.md` §4.0 technical notes).
StrutStyle herdrStrut(TextStyle style) => StrutStyle.fromTextStyle(
  style,
  forceStrutHeight: true,
  leadingDistribution: TextLeadingDistribution.even,
);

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
