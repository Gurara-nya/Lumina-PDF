import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Corner radii (all corners are drawn as continuous-curvature superellipses).
abstract final class Corners {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 16;
  static const double lg = 20;
  static const double xl = 24;
  static const double xxl = 28;
  static const double group = 26;
  static const double alert = 34;
  static const double pill = 999;

  static BorderRadius all(double r) => BorderRadius.all(Radius.circular(r));

  static ShapeBorder shape(double r, {BorderSide side = BorderSide.none}) =>
      RoundedSuperellipseBorder(borderRadius: all(r), side: side);
}

/// Layout metrics.
abstract final class Insets {
  static const double compactBreakpoint = 720;
  static const double expandedBreakpoint = 1080;

  /// Page side margin: clears display cutouts in landscape and centres the
  /// content column at [maxContent] on wide windows.
  static double page(BuildContext context, {double maxContent = 1360}) {
    final w = MediaQuery.sizeOf(context).width;
    final pad = MediaQuery.paddingOf(context);
    final base = w < 400 ? 16.0 : (w < Insets.compactBreakpoint ? 20.0 : 28.0);
    final safe = pad.left > pad.right ? pad.left : pad.right;
    final centred = (w - maxContent) / 2;
    return centred > base + safe ? centred : base + safe;
  }

  static const double gap = 12;
  static const double cardPadding = 18;

  /// Mobile floating dock geometry (iOS 27 tab bar).
  static const double dockHeight = 62;
  static const double dockMargin = 21;

  /// Glass bar buttons.
  static const double barButton = 44;
  static const double barButtonDesktop = 38;
}

extension LayoutContext on BuildContext {
  bool get isCompact => MediaQuery.sizeOf(this).width < Insets.compactBreakpoint;
  bool get isExpanded => MediaQuery.sizeOf(this).width >= Insets.expandedBreakpoint;
  bool get isDesktop => switch (Theme.of(this).platform) {
    TargetPlatform.windows || TargetPlatform.linux || TargetPlatform.macOS => true, _ => false,
  };
  double get barButtonSize => isDesktop ? Insets.barButtonDesktop : Insets.barButton;
}

/// iOS-style type ramp (size / line-height), scaled down on desktop where the
/// pointer and viewing distance call for denser text.
abstract final class TypeRamp {
  static double get desktopScale => (Platform.isWindows || Platform.isLinux || Platform.isMacOS) ? 0.88 : 1.0;

  static TextStyle _s(double size, double leading, FontWeight weight, {double tracking = 0}) {
    final k = desktopScale;
    return TextStyle(
      fontSize: size * k,
      height: leading / size,
      fontWeight: weight,
      letterSpacing: tracking,
    );
  }

  static TextStyle get display => _s(40, 46, FontWeight.w800, tracking: -0.6);
  static TextStyle get largeTitle => _s(34, 41, FontWeight.w800, tracking: -0.4);
  static TextStyle get title1 => _s(28, 34, FontWeight.w700, tracking: -0.3);
  static TextStyle get pageTitle => _s(24, 30, FontWeight.w700, tracking: -0.2);
  static TextStyle get title2 => _s(22, 28, FontWeight.w700, tracking: -0.2);
  static TextStyle get title3 => _s(20, 25, FontWeight.w600);
  static TextStyle get headline => _s(17, 22, FontWeight.w600);
  static TextStyle get body => _s(17, 22, FontWeight.w400);
  static TextStyle get callout => _s(16, 21, FontWeight.w400);
  static TextStyle get subheadline => _s(15, 20, FontWeight.w400);
  static TextStyle get footnote => _s(13, 18, FontWeight.w400);
  static TextStyle get caption1 => _s(12, 16, FontWeight.w400);
  static TextStyle get caption2 => _s(11, 13, FontWeight.w500);

  /// Large numerals on dashboard cards.
  static TextStyle get numeral => _s(30, 34, FontWeight.w700, tracking: -0.6);
}
