import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'colors.dart';
import 'motion.dart';
import 'tokens.dart';
import 'transitions.dart';

/// Builds Lumina's ThemeData: a FlClash-style seeded scheme, iOS type ramp,
/// continuous corners, fills instead of borders, and spring transitions.
ThemeData buildLuminaTheme({
  required Color seed,
  required Brightness brightness,
  ColorStyle style = ColorStyle.vivid,
  bool pureBlack = false,
}) {
  final scheme = seededColorScheme(seed: seed, brightness: brightness, style: style, pureBlack: pureBlack);
  final colors = LuminaColors.from(scheme);
  final dark = brightness == Brightness.dark;

  final fontFamily = Platform.isWindows ? 'Microsoft YaHei UI' : null;
  const fallback = ['Microsoft YaHei', 'PingFang SC', 'Noto Sans CJK SC', 'Noto Sans SC', 'Segoe UI'];
  TextStyle t(TextStyle s, Color c) => s.copyWith(color: c, fontFamily: fontFamily, fontFamilyFallback: fallback);
  final on = scheme.onSurface;
  final onVar = scheme.onSurfaceVariant;

  final textTheme = TextTheme(
    displayLarge: t(TypeRamp.display, on),
    displayMedium: t(TypeRamp.largeTitle, on),
    displaySmall: t(TypeRamp.title1, on),
    headlineLarge: t(TypeRamp.title1, on),
    headlineMedium: t(TypeRamp.pageTitle, on),
    headlineSmall: t(TypeRamp.title2, on),
    titleLarge: t(TypeRamp.title3, on),
    titleMedium: t(TypeRamp.headline, on),
    titleSmall: t(TypeRamp.subheadline.copyWith(fontWeight: FontWeight.w600), on),
    bodyLarge: t(TypeRamp.body, on),
    bodyMedium: t(TypeRamp.subheadline, on),
    bodySmall: t(TypeRamp.footnote, onVar),
    labelLarge: t(TypeRamp.subheadline.copyWith(fontWeight: FontWeight.w600), on),
    labelMedium: t(TypeRamp.footnote.copyWith(fontWeight: FontWeight.w500), onVar),
    labelSmall: t(TypeRamp.caption2, onVar),
  );

  final buttonText = TypeRamp.subheadline.copyWith(fontWeight: FontWeight.w600, fontFamily: fontFamily, fontFamilyFallback: fallback);
  final buttonHeight = (Platform.isWindows || Platform.isMacOS || Platform.isLinux) ? 38.0 : 44.0;

  WidgetStateProperty<Color?> overlay(Color c) => WidgetStateProperty.resolveWith((states) {
    if (states.contains(WidgetState.pressed)) return c.withValues(alpha: 0.10);
    if (states.contains(WidgetState.hovered)) return c.withValues(alpha: 0.05);
    if (states.contains(WidgetState.focused)) return c.withValues(alpha: 0.08);
    return null;
  });

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: fontFamily,
    fontFamilyFallback: fallback,
    textTheme: textTheme,
    scaffoldBackgroundColor: colors.page,
    canvasColor: colors.page,
    visualDensity: VisualDensity.standard,
    splashFactory: Platform.isAndroid ? InkSparkle.splashFactory : NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: on.withValues(alpha: 0.04),
    dividerColor: colors.divider,
    extensions: [colors],
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: LuminaPageTransitionsBuilder(),
        TargetPlatform.windows: LuminaPageTransitionsBuilder(),
        TargetPlatform.linux: LuminaPageTransitionsBuilder(),
        TargetPlatform.macOS: LuminaPageTransitionsBuilder(),
        TargetPlatform.iOS: LuminaPageTransitionsBuilder(),
      },
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: colors.card,
      surfaceTintColor: Colors.transparent,
      shape: Corners.shape(Corners.xl),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(64, buttonHeight)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 20)),
        shape: const WidgetStatePropertyAll(StadiumBorder()),
        textStyle: WidgetStatePropertyAll(buttonText),
        elevation: const WidgetStatePropertyAll(0),
        overlayColor: overlay(scheme.onPrimary),
        animationDuration: Motion.short,
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(64, buttonHeight)),
        shape: const WidgetStatePropertyAll(StadiumBorder()),
        textStyle: WidgetStatePropertyAll(buttonText),
        elevation: const WidgetStatePropertyAll(0),
        backgroundColor: WidgetStatePropertyAll(colors.block),
        foregroundColor: WidgetStatePropertyAll(on),
        overlayColor: overlay(on),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(64, buttonHeight)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 18)),
        shape: const WidgetStatePropertyAll(StadiumBorder()),
        side: const WidgetStatePropertyAll(BorderSide.none),
        textStyle: WidgetStatePropertyAll(buttonText),
        backgroundColor: WidgetStatePropertyAll(colors.block),
        foregroundColor: WidgetStatePropertyAll(on),
        overlayColor: overlay(on),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(48, buttonHeight)),
        shape: const WidgetStatePropertyAll(StadiumBorder()),
        textStyle: WidgetStatePropertyAll(buttonText),
        foregroundColor: WidgetStatePropertyAll(scheme.primary),
        overlayColor: overlay(scheme.primary),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStatePropertyAll(on),
        overlayColor: overlay(on),
      ),
    ),
    listTileTheme: ListTileThemeData(
      shape: Corners.shape(Corners.md),
      iconColor: onVar,
      textColor: on,
      titleTextStyle: textTheme.bodyLarge,
      subtitleTextStyle: textTheme.bodySmall,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.floating,
      surfaceTintColor: Colors.transparent,
      shape: Corners.shape(Corners.alert),
      elevation: 0,
      titleTextStyle: textTheme.titleMedium,
      contentTextStyle: textTheme.bodyMedium,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: dark ? colors.card : colors.page,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: dark ? colors.card : colors.page,
      shape: const RoundedSuperellipseBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Corners.alert)),
      ),
      showDragHandle: false,
      elevation: 0,
      modalElevation: 0,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: colors.floating,
      surfaceTintColor: Colors.transparent,
      shape: Corners.shape(Corners.lg),
      elevation: 6,
      textStyle: textTheme.bodyMedium,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: scheme.inverseSurface,
      contentTextStyle: textTheme.bodyMedium?.copyWith(color: scheme.onInverseSurface),
      shape: Corners.shape(Corners.lg),
      elevation: 0,
    ),
    textSelectionTheme: TextSelectionThemeData(
      selectionColor: SelectionTint.of(scheme, darkSurface: dark),
      cursorColor: scheme.primary,
      selectionHandleColor: scheme.primary,
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 450),
      decoration: ShapeDecoration(color: scheme.inverseSurface.withValues(alpha: 0.94), shape: Corners.shape(10)),
      textStyle: TextStyle(color: scheme.onInverseSurface, fontSize: 12, fontWeight: FontWeight.w500),
    ),
    dividerTheme: DividerThemeData(color: colors.divider, thickness: 0.5, space: 0.5),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.block,
      isDense: true,
      hintStyle: textTheme.bodyMedium?.copyWith(color: onVar.withValues(alpha: 0.8)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(borderRadius: Corners.all(14), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(borderRadius: Corners.all(14), borderSide: BorderSide.none),
      focusedBorder: OutlineInputBorder(
        borderRadius: Corners.all(14),
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 5,
      activeTrackColor: scheme.primary,
      inactiveTrackColor: colors.inset,
      thumbColor: Colors.white,
      overlayColor: scheme.primary.withValues(alpha: 0.10),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 11, elevation: 2, pressedElevation: 3),
      trackShape: const RoundedRectSliderTrackShape(),
      showValueIndicator: ShowValueIndicator.onDrag,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: colors.block,
      selectedColor: scheme.primary,
      labelStyle: textTheme.labelMedium?.copyWith(color: on),
      side: BorderSide.none,
      shape: const StadiumBorder(),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: scheme.primary, linearTrackColor: colors.inset),
    scrollbarTheme: ScrollbarThemeData(
      radius: const Radius.circular(8),
      thickness: const WidgetStatePropertyAll(6),
      thumbColor: WidgetStatePropertyAll(on.withValues(alpha: 0.28)),
    ),
  );
}
