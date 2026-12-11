import 'dart:ui' show Color;

/// Always-dark terminal colors mirrored by the shared kit's color-ansi tokens.
abstract final class HerdrAnsiPalette {
  static const bg = Color(0xFF090D12);
  static const fg = Color(0xFFE6EDF3);
  static const muted = Color(0xFF9FB0C3);
  static const link = Color(0xFF14B8A6);
  static const selection = Color(0x2014B8A6);

  static const palette = <Color>[
    Color(0xFF475569),
    Color(0xFFF87171),
    Color(0xFF4ADE80),
    Color(0xFFFBBF24),
    Color(0xFF60A5FA),
    Color(0xFFC084FC),
    Color(0xFF2DD4BF),
    Color(0xFFCBD5E1),
    Color(0xFF94A3B8),
    Color(0xFFFCA5A5),
    Color(0xFF86EFAC),
    Color(0xFFFDE047),
    Color(0xFF93C5FD),
    Color(0xFFD8B4FE),
    Color(0xFF5EEAD4),
    Color(0xFFF8FAFC),
  ];

  static Color indexed(int index) {
    RangeError.checkValueInInterval(index, 0, 255, 'index');
    if (index < palette.length) return palette[index];
    if (index >= 232) {
      final level = 8 + (index - 232) * 10;
      return Color.fromARGB(255, level, level, level);
    }
    final cube = index - 16;
    return Color.fromARGB(
      255,
      _cubeLevel(cube ~/ 36),
      _cubeLevel(cube ~/ 6 % 6),
      _cubeLevel(cube % 6),
    );
  }

  /// Resolves the 24-bit RGB value carried by a truecolor SGR.
  static Color trueColor(int rgb) {
    RangeError.checkValueInInterval(rgb, 0, 0xffffff, 'rgb');
    return Color(0xff000000 | rgb);
  }

  static int _cubeLevel(int step) => step == 0 ? 0 : 55 + step * 40;
}
