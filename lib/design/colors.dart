import 'dart:math' as math;

import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';

/// How a single seed colour becomes a whole look.
enum ColorStyle {
  vivid('鲜明', '种子色即强调色，背景保持中性灰'),
  tinted('浸染', '背景也染上种子色的色相'),
  soft('柔和', '更克制的 Material 强调色'),
  monochrome('单色', '去掉色相，只留明暗');

  const ColorStyle(this.label, this.description);

  final String label;
  final String description;

  static ColorStyle fromName(String? name) =>
      ColorStyle.values.firstWhere((e) => e.name == name, orElse: () => ColorStyle.vivid);
}

/// System-style accent presets.
enum AccentPreset {
  blue('蓝', Color(0xFF007AFF)),
  indigo('靛', Color(0xFF5856D6)),
  purple('紫', Color(0xFFAF52DE)),
  pink('粉', Color(0xFFFF2D55)),
  red('红', Color(0xFFFF3B30)),
  orange('橙', Color(0xFFFF9500)),
  yellow('黄', Color(0xFFFFCC00)),
  green('绿', Color(0xFF34C759)),
  mint('薄荷', Color(0xFF00C7BE)),
  teal('青', Color(0xFF30B0C7)),
  brown('棕', Color(0xFFA2845E)),
  graphite('石墨', Color(0xFF8E8E93));

  const AccentPreset(this.label, this.color);

  final String label;
  final Color color;
}

/// The four surface depths. Each surface is one step lighter than the one it
/// sits on; structure comes from fills, never borders.
enum SurfaceLevel { page, card, block, inset }

/// The single text-selection tint: text fields, search and the PDF page all
/// mark selected text with the accent at this strength.
abstract final class SelectionTint {
  /// Over light paper the PDF page multiplies this in, so ink keeps its full
  /// contrast; over dark surfaces it is added and stays brighter.
  static double alpha({required bool darkSurface}) => darkSurface ? 0.40 : 0.28;

  static Color of(ColorScheme scheme, {required bool darkSurface}) =>
      scheme.primary.withValues(alpha: alpha(darkSurface: darkSurface));
}

/// Builds the app scheme: Material's scheme for the seed, with surfaces held
/// near gray, the seed kept as the accent, and dark levels spread further.
ColorScheme seededColorScheme({
  required Color seed,
  required Brightness brightness,
  ColorStyle style = ColorStyle.vivid,
  bool pureBlack = false,
}) {
  final dark = brightness == Brightness.dark;
  final variant = switch (style) {
    ColorStyle.vivid || ColorStyle.tinted => DynamicSchemeVariant.content,
    ColorStyle.soft => DynamicSchemeVariant.tonalSpot,
    ColorStyle.monochrome => DynamicSchemeVariant.monochrome,
  };
  final base = ColorScheme.fromSeed(seedColor: seed, brightness: brightness, dynamicSchemeVariant: variant);
  final hct = Hct.fromInt(seed.toARGB32());
  final hue = hct.hue;

  final neutralChroma = switch (style) {
    ColorStyle.tinted => math.min(hct.chroma / 6, 10.0),
    ColorStyle.monochrome => 0.0,
    _ => math.min(hct.chroma, 3.0),
  };
  Color n(double tone, {double? cap}) =>
      Color(Hct.from(hue, cap == null ? neutralChroma : math.min(neutralChroma, cap), tone).toInt());
  final variantChroma = style == ColorStyle.monochrome ? 0.0 : math.min(neutralChroma + 1.5, 4.0);
  Color nv(double tone) => Color(Hct.from(hue, variantChroma, tone).toInt());

  var scheme = base.copyWith(
    surface: dark ? n(6) : n(98, cap: style == ColorStyle.tinted ? null : 1.5),
    surfaceDim: dark ? n(6) : n(87),
    surfaceBright: dark ? n(24) : n(98.5, cap: style == ColorStyle.tinted ? null : 1.5),
    surfaceContainerLowest: dark ? n(4) : n(100),
    surfaceContainerLow: dark ? n(10) : n(96),
    surfaceContainer: dark ? n(15) : n(94),
    surfaceContainerHigh: dark ? n(21) : n(92),
    surfaceContainerHighest: dark ? n(27) : n(90),
    onSurface: dark ? n(97) : n(10),
    onSurfaceVariant: dark ? nv(78) : nv(38),
    outline: dark ? nv(58) : nv(54),
    outlineVariant: dark ? nv(30) : nv(84),
    inverseSurface: dark ? n(92) : n(20),
    onInverseSurface: dark ? n(18) : n(96),
  );

  if (style == ColorStyle.vivid || style == ColorStyle.tinted) {
    final tone = dark ? (hct.tone + 3).clamp(50.0, 75.0) : hct.tone.clamp(35.0, 60.0);
    final primary = Color(Hct.from(hue, hct.chroma, tone).toInt());
    final onPrimary = (dark ? tone > 60 : tone >= 60)
        ? Color(Hct.from(hue, math.min(hct.chroma, 16), 10).toInt())
        : Colors.white;
    final containerPalette = TonalPalette.of(hue, math.min(hct.chroma, 48));
    scheme = scheme.copyWith(
      primary: primary,
      onPrimary: onPrimary,
      primaryContainer: Color(containerPalette.get(dark ? 30 : 90)),
      onPrimaryContainer: Color(containerPalette.get(dark ? 90 : 30)),
      surfaceTint: primary,
    );
  }

  if (dark && pureBlack) {
    scheme = scheme.copyWith(
      surface: Colors.black,
      surfaceDim: Colors.black,
      surfaceContainerLowest: Colors.black,
      surfaceContainerLow: n(6),
    );
  }
  return scheme;
}

/// App-specific colour roles that Material does not name.
@immutable
class LuminaColors extends ThemeExtension<LuminaColors> {
  const LuminaColors({
    required this.page,
    required this.card,
    required this.block,
    required this.inset,
    required this.floating,
    required this.chrome,
    required this.divider,
    required this.success,
    required this.successContainer,
    required this.onSuccessContainer,
    required this.warning,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.destructive,
    required this.isDark,
  });

  factory LuminaColors.from(ColorScheme s) {
    final dark = s.brightness == Brightness.dark;
    final green = TonalPalette.of(145, 60);
    final greenC = TonalPalette.of(145, 16);
    final orange = TonalPalette.of(60, 70);
    final orangeC = TonalPalette.of(60, 16);
    return LuminaColors(
      page: dark ? s.surface : s.surfaceContainer,
      card: dark ? s.surfaceContainer : s.surfaceBright,
      block: dark ? s.surfaceContainerHigh : s.surfaceContainer,
      inset: s.surfaceContainerHighest,
      floating: dark ? s.surfaceContainerHigh : s.surfaceBright,
      chrome: dark ? s.surfaceContainerLow : s.surfaceContainerHighest,
      divider: s.onSurface.withValues(alpha: 0.14),
      success: Color(green.get(dark ? 80 : 40)),
      successContainer: Color(greenC.get(dark ? 30 : 90)),
      onSuccessContainer: Color(greenC.get(dark ? 90 : 30)),
      warning: Color(orange.get(dark ? 80 : 45)),
      warningContainer: Color(orangeC.get(dark ? 30 : 90)),
      onWarningContainer: Color(orangeC.get(dark ? 90 : 30)),
      destructive: dark ? const Color(0xFFFF453A) : const Color(0xFFFF3B30),
      isDark: dark,
    );
  }

  final Color page;
  final Color card;
  final Color block;
  final Color inset;
  final Color floating;
  final Color chrome;
  final Color divider;
  final Color success;
  final Color successContainer;
  final Color onSuccessContainer;
  final Color warning;
  final Color warningContainer;
  final Color onWarningContainer;
  final Color destructive;
  final bool isDark;

  Color level(SurfaceLevel l) => switch (l) {
    SurfaceLevel.page => page,
    SurfaceLevel.card => card,
    SurfaceLevel.block => block,
    SurfaceLevel.inset => inset,
  };

  @override
  LuminaColors copyWith() => this;

  @override
  LuminaColors lerp(ThemeExtension<LuminaColors>? other, double t) {
    if (other is! LuminaColors) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return LuminaColors(
      page: c(page, other.page),
      card: c(card, other.card),
      block: c(block, other.block),
      inset: c(inset, other.inset),
      floating: c(floating, other.floating),
      chrome: c(chrome, other.chrome),
      divider: c(divider, other.divider),
      success: c(success, other.success),
      successContainer: c(successContainer, other.successContainer),
      onSuccessContainer: c(onSuccessContainer, other.onSuccessContainer),
      warning: c(warning, other.warning),
      warningContainer: c(warningContainer, other.warningContainer),
      onWarningContainer: c(onWarningContainer, other.onWarningContainer),
      destructive: c(destructive, other.destructive),
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

extension LuminaThemeContext on BuildContext {
  ThemeData get theme => Theme.of(this);
  ColorScheme get scheme => Theme.of(this).colorScheme;
  TextTheme get text => Theme.of(this).textTheme;
  LuminaColors get colors => Theme.of(this).extension<LuminaColors>() ?? LuminaColors.from(Theme.of(this).colorScheme);
}
