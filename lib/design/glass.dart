import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kDebugMode, listEquals;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'goo.dart';

export 'goo.dart' show GlassPill, GooShape, stretchRect;

part 'glass_capture.dart';

/// Loads and owns the Liquid Glass refraction shader.
///
/// Refraction uses an ordinary image sampler on Impeller. Other renderers
/// draw the same frosted capture and preserve the material tint.
abstract final class LiquidGlassEngine {
  static ui.FragmentProgram? _program;
  static Object? _error;
  static Future<void> warmUp() async {
    if (_program != null) return;
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    try {
      _program = await ui.FragmentProgram.fromAsset('shaders/liquid_glass.frag');
    } catch (e) {
      _error = e;
      debugPrint('LiquidGlass: refraction shader unavailable ($e)');
      return;
    }

  }

  static bool get refractionAvailable => _program != null;
  static Object? get lastError => _error;

  static ui.FragmentShader? createShader() => _program?.fragmentShader();
}

/// Debug switch for the refraction shader: 0 off, 1 coordinate map, 2 bevel.
const int kLiquidGlassDebugMode = int.fromEnvironment('LG_DEBUG');

/// Diagnostics: forces the frost-only fallback even where refraction works.
const bool kLiquidGlassNoRefraction = bool.fromEnvironment('LG_NO_REFRACTION');

/// How much a glass surface favours transparency over legibility.
enum GlassVariant {
  /// Floating controls over content: very clear, strongest lensing.
  clear(tint: 0.62, blur: 0.72, lens: 1.15),

  /// Bars, docks and capsules.
  regular(tint: 1.0, blur: 1.0, lens: 1.0),

  /// Menus, alerts and sheets that carry text.
  thick(tint: 1.40, blur: 1.42, lens: 0.75),

  /// A raised selector: a clear centre over the already frosted base.
  selectionLens(tint: 0.24, blur: 0, lens: -0.78);

  const GlassVariant({required this.tint, required this.blur, required this.lens});

  final double tint;
  final double blur;
  final double lens;

  /// How strongly the backdrop is tone-mapped away from the symbols drawn on
  /// this glass: bright paper is dimmed under dark glass, dark paper is lifted
  /// under light glass. A raised selection lens shows its content unchanged.
  double legibility(bool dark) => switch (this) {
    clear => dark ? 0.40 : -0.22,
    regular => dark ? 0.44 : -0.26,
    thick => dark ? 0.50 : -0.32,
    selectionLens => 0,
  };

  /// Glass that carries text (menus, sheets) stays darker in dark mode, so a
  /// white PDF page behind it cannot wash it out to mid-grey.
  double tintFor(bool dark) => this == thick && dark ? 1.72 : tint;
}

/// Global glass appearance (from user settings and the colour scheme).
@immutable
class GlassThemeData {
  const GlassThemeData({
    required this.brightness,
    required this.tint,
    required this.tintOpacity,
    required this.opaqueColor,
    required this.blurSigma,
    required this.saturation,
    required this.refraction,
    required this.enabled,
    this.legibility = 0,
  });

  /// Measured on iOS 27 and FlClash: white at 52% in light; the highest
  /// container at 60% in dark, with a stronger vibrancy lift in light.
  factory GlassThemeData.fromScheme(
    ColorScheme scheme, {
    required Color opaqueColor,
    bool enabled = true,
    bool refraction = true,
    double intensity = 1.0,
  }) {
    final dark = scheme.brightness == Brightness.dark;
    return GlassThemeData(
      brightness: scheme.brightness,
      tint: dark ? scheme.surfaceContainerHighest : Color.lerp(Colors.white, scheme.surfaceBright, 0.35)!,
      tintOpacity: ((dark ? 0.48 : 0.38) * (0.75 + 0.25 * intensity)).clamp(0.2, 0.9),
      opaqueColor: opaqueColor,
      blurSigma: 11 * intensity.clamp(0.5, 1.6),
      saturation: dark ? 1.30 : 1.48,
      refraction: refraction,
      enabled: enabled,
      legibility: 1,
    );
  }

  final Brightness brightness;
  final Color tint;
  final double tintOpacity;
  final Color opaqueColor;
  final double blurSigma;
  final double saturation;
  final bool refraction;

  /// When false (setting off, or reduce transparency) glass draws an opaque
  /// floating fill instead.
  final bool enabled;

  /// Scales each variant's backdrop tone mapping ([GlassVariant.legibility]).
  /// 0 shows the backdrop as captured, which optical checks rely on.
  final double legibility;

  bool get isDark => brightness == Brightness.dark;

  @override
  bool operator ==(Object other) =>
      other is GlassThemeData &&
      other.brightness == brightness &&
      other.tint == tint &&
      other.tintOpacity == tintOpacity &&
      other.opaqueColor == opaqueColor &&
      other.blurSigma == blurSigma &&
      other.saturation == saturation &&
      other.refraction == refraction &&
      other.enabled == enabled &&
      other.legibility == legibility;

  @override
  int get hashCode =>
      Object.hash(brightness, tint, tintOpacity, opaqueColor, blurSigma, saturation, refraction, enabled, legibility);
}

class GlassTheme extends StatelessWidget {
  const GlassTheme({super.key, required this.data, required this.child});
  final GlassThemeData data;
  final Widget child;

  static GlassThemeData of(BuildContext context) {
    final theme = context.dependOnInheritedWidgetOfExactType<_GlassThemeScope>();
    if (theme != null) return theme.data;
    final scheme = Theme.of(context).colorScheme;
    return GlassThemeData.fromScheme(scheme, opaqueColor: scheme.surfaceContainerHigh);
  }

  @override
  Widget build(BuildContext context) {
    // Always the same structure: turning glass off or on must not rebuild the
    // app below (readers, scroll positions, a control mid-glide).
    return _GlassThemeScope(data: data, child: GlassCaptureHost(enabled: data.enabled, child: child));
  }
}

class _GlassThemeScope extends InheritedWidget {
  const _GlassThemeScope({required this.data, required super.child});
  final GlassThemeData data;
  @override
  bool updateShouldNotify(_GlassThemeScope oldWidget) => oldWidget.data != data;
}

/// What a finger is doing to the control it presses, published to the glass
/// inside it: how far it tugs the glass (already rubber-banded) and where it
/// lights it (global position; a hovering mouse lights it softly too).
@immutable
class PressPull {
  const PressPull({this.pull = Offset.zero, this.glowAt, this.glow = 0});

  final Offset pull;
  final Offset? glowAt;
  final double glow;

  @override
  bool operator ==(Object other) =>
      other is PressPull && other.pull == pull && other.glowAt == glowAt && other.glow == glow;

  @override
  int get hashCode => Object.hash(pull, glowAt, glow);
}

class PressScope extends InheritedWidget {
  const PressScope({super.key, required this.data, required super.child});

  final PressPull data;

  static PressPull? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<PressScope>()?.data;

  @override
  bool updateShouldNotify(PressScope oldWidget) => oldWidget.data != data;
}

/// Shadow presets measured from iOS 27 (via FlClash).
enum GlassShadow {
  none,

  /// Docks and bars: barely-there, below only.
  dock,

  /// Buttons floating over content.
  button,

  /// Menus and alerts: one wide soft shadow.
  menu,

  /// A lifted lens: short and close, falls 8 pt.
  lens,
}

/// Resting optical style of a control that shares a glass surface with a menu.
typedef GlassMaterial = ({GlassVariant variant, GlassShadow shadow, Color? tint});
typedef _ShadowPaint = ({double alpha, double blur, double dy});

extension on GlassShadow {
  _ShadowPaint resolve(bool dark, double opacity) {
    final (alpha, blur, dy) = switch (this) {
      GlassShadow.none => (0.0, 0.0, 0.0),
      GlassShadow.dock => (dark ? 0.30 : 0.07, 16.0, 6.0),
      GlassShadow.button => (dark ? 0.34 : 0.11, 12.0, 4.0),
      GlassShadow.menu => (dark ? 0.18 : 0.12, 29.0, 8.0),
      GlassShadow.lens => (dark ? 0.36 : 0.16, 14.0, 8.0),
    };
    return (alpha: alpha * opacity.clamp(0.0, 1.0), blur: blur, dy: dy);
  }
}

/// The Liquid Glass material: translucent, refractive, with an added-light
/// rim and continuous (superellipse) corners.
///
/// A [GlassCaptureHost] supplies the pixels behind this pane.
class LiquidGlass extends StatefulWidget {
  const LiquidGlass({
    super.key,
    required this.child,
    this.borderRadius = 26,
    this.padding,
    this.variant = GlassVariant.regular,
    this.tint,
    this.tintOpacity,
    this.shadow = GlassShadow.dock,
    this.shadowOpacity = 1,
    this.lensStrength = 1,
    this.rimStrength = 1,
    this.brightness = 1,
    this.magnify = 0,
    this.lensBrightness = 1,
    this.glowAt,
    this.glow = 0,
    this.grouped = true,
    this.followPress = true,
  });

  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final GlassVariant variant;

  /// Tints the glass (a "prominent" glass button, a selected platter).
  final Color? tint;
  final double? tintOpacity;
  final GlassShadow shadow;
  final double shadowOpacity;
  final double lensStrength;
  final double rimStrength;

  /// Extra light added while pressed (1 = none).
  final double brightness;

  /// Magnification of what is seen through the glass (0 = none).
  final double magnify;

  /// Multiplier on the light passing through (dark-mode lenses brighten).
  final double lensBrightness;

  /// Where a finger is (local), and how strongly it lights the glass.
  final Offset? glowAt;
  final double glow;

  /// Compatibility flag. Shared sampling now follows paint order and overlap.
  final bool grouped;

  /// Stretch towards (and light up under) a finger pressing an enclosing
  /// [PressScope], e.g. the button this glass belongs to.
  final bool followPress;

  @override
  State<LiquidGlass> createState() => _LiquidGlassState();
}

class _LiquidGlassState extends State<LiquidGlass> {
  @override
  Widget build(BuildContext context) {
    Widget content = widget.child;
    if (widget.padding != null) content = Padding(padding: widget.padding!, child: content);
    final press = widget.followPress ? PressScope.maybeOf(context) : null;
    return _LiquidGlassSurface(
      config: _GlassConfig.resolve(
        context,
        radius: widget.borderRadius,
        superellipse: true,
        pull: press?.pull ?? Offset.zero,
        glowGlobal: widget.glowAt == null ? press?.glowAt : null,
        pressGlow: press?.glow ?? 0,
        variant: widget.variant,
        tint: widget.tint,
        tintOpacity: widget.tintOpacity,
        shadow: widget.shadow,
        shadowOpacity: widget.shadowOpacity,
        lens: widget.lensStrength,
        rim: widget.rimStrength,
        brightness: widget.brightness,
        magnify: widget.magnify,
        lensBrightness: widget.lensBrightness,
        glowAt: widget.glowAt,
        glow: widget.glow,
        clipChild: true,
      ),
      goo: null,
      child: content,
    );
  }
}

/// Glass whose body is the fused outline of several pills ([GooShape]):
/// droplets that melt into each other, bulges, stretching lenses.
///
/// The [child] is laid out at this widget's size and painted on top of the
/// glass without clipping, so labels can sit above a lens.
class GooGlass extends StatefulWidget {
  const GooGlass({
    super.key,
    required this.shape,
    this.captureBounds,
    this.child,
    this.variant = GlassVariant.regular,
    this.blendTo,
    this.materialProgress = 0,
    this.tint,
    this.tintOpacity,
    this.shadow = GlassShadow.button,
    this.shadowOpacity = 1,
    this.lensStrength = 1,
    this.rimStrength = 1,
    this.brightness = 1,
    this.magnify = 0,
    this.lensBrightness = 1,
    this.glowAt,
    this.glow = 0,
    this.grouped = false,
  });

  final GooShape shape;
  /// Local region swept during a morph, used to keep its source texture stable.
  final Rect? captureBounds;
  final Widget? child;
  final GlassVariant variant;
  /// Interpolates this pane's tint, frost, lens and shadow on its existing outline.
  final GlassMaterial? blendTo;
  final double materialProgress;
  final Color? tint;
  final double? tintOpacity;
  final GlassShadow shadow;
  final double shadowOpacity;
  final double lensStrength;
  final double rimStrength;
  final double brightness;
  final double magnify;
  final double lensBrightness;
  final Offset? glowAt;
  final double glow;
  final bool grouped;

  @override
  State<GooGlass> createState() => _GooGlassState();
}

class _GooGlassState extends State<GooGlass> {
  @override
  Widget build(BuildContext context) {
    final first = widget.shape.pills.first;
    return _LiquidGlassSurface(
      config: _GlassConfig.resolve(
        context,
        radius: first.effectiveRadius,
        superellipse: false,
        pull: Offset.zero,
        glowGlobal: null,
        pressGlow: 0,
        variant: widget.variant,
        blendTo: widget.blendTo,
        materialProgress: widget.materialProgress,
        tint: widget.tint,
        tintOpacity: widget.tintOpacity,
        shadow: widget.shadow,
        shadowOpacity: widget.shadowOpacity,
        lens: widget.lensStrength,
        rim: widget.rimStrength,
        brightness: widget.brightness,
        magnify: widget.magnify,
        lensBrightness: widget.lensBrightness,
        glowAt: widget.glowAt,
        glow: widget.glow,
        clipChild: false,
      ),
      goo: widget.shape,
      captureBounds: widget.captureBounds,
      child: widget.child ?? const SizedBox.expand(),
    );
  }
}

/// Glass shaped by an arbitrary continuous [path] in local coordinates (such as
/// a fused multi-line text selection contour).
class LiquidGlassPath extends StatelessWidget {
  const LiquidGlassPath({
    super.key,
    required this.path,
    this.bounds,
    this.rimRadius = 8,
    this.refractionPills,
    this.refractionBlends,
    this.captureBounds,
    this.child,
    this.variant = GlassVariant.selectionLens,
    this.tint,
    this.tintOpacity,
    this.tintBlendMode = BlendMode.srcOver,
    this.outlineColor,
    this.outlineWidth = 0,
    this.shadow = GlassShadow.lens,
    this.shadowOpacity = 1,
    this.lensStrength = 1,
    this.rimStrength = 1,
    this.brightness = 1,
    this.magnify = 0,
    this.lensBrightness = 1,
    this.glowAt,
    this.glow = 0,
    this.clipChild = false,
  });

  final Path path;
  final Rect? bounds;
  final double rimRadius;
  final List<GlassPill>? refractionPills;
  final List<double>? refractionBlends;
  final Rect? captureBounds;
  final Widget? child;
  final GlassVariant variant;
  final Color? tint;
  final double? tintOpacity;
  final BlendMode tintBlendMode;
  final Color? outlineColor;
  final double outlineWidth;
  final GlassShadow shadow;
  final double shadowOpacity;
  final double lensStrength;
  final double rimStrength;
  final double brightness;
  final double magnify;
  final double lensBrightness;
  final Offset? glowAt;
  final double glow;
  final bool clipChild;

  @override
  Widget build(BuildContext context) {
    return _LiquidGlassSurface(
      config: _GlassConfig.resolve(
        context,
        radius: rimRadius,
        superellipse: false,
        pull: Offset.zero,
        glowGlobal: null,
        pressGlow: 0,
        variant: variant,
        tint: tint,
        tintOpacity: tintOpacity,
        tintBlendMode: tintBlendMode,
        outlineColor: outlineColor,
        outlineWidth: outlineWidth,
        shadow: shadow,
        shadowOpacity: shadowOpacity,
        lens: lensStrength,
        rim: rimStrength,
        brightness: brightness,
        magnify: magnify,
        lensBrightness: lensBrightness,
        glowAt: glowAt,
        glow: glow,
        clipChild: clipChild,
      ),
      goo: null,
      customPath: path,
      customBounds: bounds,
      customPills: refractionPills,
      customBlends: refractionBlends,
      captureBounds: captureBounds,
      child: child ?? const SizedBox.expand(),
    );
  }
}

// ---------------------------------------------------------------------------
// Render object: shadow, backdrop (frost + vibrancy + refraction), body, rim
// ---------------------------------------------------------------------------

@immutable
class _GlassConfig {
  const _GlassConfig({
    required this.enabled,
    required this.dark,
    required this.opaqueFill,
    required this.tint,
    required this.tintBlendMode,
    required this.outlineColor,
    required this.outlineWidth,
    required this.radius,
    required this.superellipse,
    required this.shadow,
    required this.sigma,
    required this.saturation,
    required this.refraction,
    required this.lens,
    required this.rim,
    required this.brightness,
    required this.magnify,
    required this.lensBrightness,
    required this.legibility,
    required this.glowAt,
    required this.glow,
    required this.dpr,
    required this.clipChild,
    required this.pull,
    required this.glowGlobal,
  });

  factory _GlassConfig.resolve(
    BuildContext context, {
    required double radius,
    required bool superellipse,
    required Offset pull,
    required Offset? glowGlobal,
    required double pressGlow,
    required GlassVariant variant,
    GlassMaterial? blendTo,
    double materialProgress = 0,
    required Color? tint,
    required double? tintOpacity,
    BlendMode tintBlendMode = BlendMode.srcOver,
    Color? outlineColor,
    double outlineWidth = 0,
    required GlassShadow shadow,
    required double shadowOpacity,
    required double lens,
    required double rim,
    required double brightness,
    required double magnify,
    required double lensBrightness,
    required Offset? glowAt,
    required double glow,
    required bool clipChild,
  }) {
    final glass = GlassTheme.of(context);
    final dark = glass.isDark;
    Color tintFor(GlassVariant v, Color? color, double? alpha) {
      final opacity = alpha ?? (color == null ? glass.tintOpacity * v.tintFor(dark) : (dark ? .86 : .8));
      return (color ?? glass.tint).withValues(alpha: opacity.clamp(0.0, 1.0));
    }

    Color fillFor(Color? color) => color != null
        ? Color.alphaBlend(color.withValues(alpha: dark ? 0.30 : 0.16), glass.opaqueColor)
        : glass.opaqueColor;
    var overlay = tintFor(variant, tint, tintOpacity), opaque = fillFor(tint);
    var blur = variant.blur, bend = variant.lens;
    var saturation = variant == GlassVariant.selectionLens ? 1.0 : glass.saturation;
    var tone = tint != null && tintOpacity == null ? 0.0 : variant.legibility(dark);
    var shade = shadow.resolve(dark, shadowOpacity);
    if (blendTo != null && materialProgress > 0) {
      final t = materialProgress.clamp(0.0, 1.0);
      double mix(double a, double b) => ui.lerpDouble(a, b, t)!;
      final v = blendTo.variant, color = blendTo.tint;
      overlay = Color.lerp(overlay, tintFor(v, color, null), t)!;
      opaque = Color.lerp(opaque, fillFor(color), t)!;
      blur = mix(blur, v.blur);
      bend = mix(bend, v.lens);
      tone = mix(tone, color == null ? v.legibility(dark) : 0);
      saturation = mix(saturation, v == GlassVariant.selectionLens ? 1 : glass.saturation);
      final end = blendTo.shadow.resolve(dark, 1);
      shade = (alpha: mix(shade.alpha, end.alpha), blur: mix(shade.blur, end.blur), dy: mix(shade.dy, end.dy));
    }
    return _GlassConfig(
      enabled: glass.enabled,
      dark: dark,
      opaqueFill: opaque,
      tint: overlay,
      tintBlendMode: tintBlendMode,
      outlineColor: outlineColor,
      outlineWidth: outlineWidth,
      radius: radius,
      superellipse: superellipse,
      shadow: shade,
      sigma: glass.blurSigma * blur,
      saturation: saturation,
      refraction: glass.refraction && LiquidGlassEngine.refractionAvailable && !kLiquidGlassNoRefraction,
      lens: lens * bend,
      rim: rim,
      brightness: brightness,
      magnify: magnify,
      lensBrightness: lensBrightness,
      legibility: tone * glass.legibility,
      glowAt: glowAt,
      glow: (glowAt != null ? glow : math.max(glow, pressGlow)).clamp(0.0, 1.0),
      dpr: MediaQuery.devicePixelRatioOf(context),
      clipChild: clipChild,
      pull: pull,
      glowGlobal: glowGlobal,
    );
  }

  final bool enabled;
  final bool dark;
  final Color opaqueFill;
  final Color tint;
  final BlendMode tintBlendMode;
  final Color? outlineColor;
  final double outlineWidth;
  final double radius;
  final bool superellipse;
  final _ShadowPaint shadow;
  final double sigma;
  final double saturation;
  final bool refraction;
  final double lens;
  final double rim;
  final double brightness;
  final double magnify;
  final double lensBrightness;

  /// Backdrop tone mapping that keeps symbols on the glass readable; see
  /// [GlassVariant.legibility].
  final double legibility;
  final Offset? glowAt;
  final double glow;
  final double dpr;
  final bool clipChild;

  /// How far a finger tugs the pane (it stretches towards it).
  final Offset pull;

  /// Where a finger (or mouse) lights the pane, in global coordinates.
  final Offset? glowGlobal;

  @override
  bool operator ==(Object other) =>
      other is _GlassConfig &&
      other.enabled == enabled &&
      other.dark == dark &&
      other.opaqueFill == opaqueFill &&
      other.tint == tint &&
      other.tintBlendMode == tintBlendMode &&
      other.outlineColor == outlineColor &&
      other.outlineWidth == outlineWidth &&
      other.radius == radius &&
      other.superellipse == superellipse &&
      other.shadow == shadow &&
      other.sigma == sigma &&
      other.saturation == saturation &&
      other.refraction == refraction &&
      other.lens == lens &&
      other.rim == rim &&
      other.brightness == brightness &&
      other.magnify == magnify &&
      other.lensBrightness == lensBrightness &&
      other.legibility == legibility &&
      other.glowAt == glowAt &&
      other.glow == glow &&
      other.dpr == dpr &&
      other.clipChild == clipChild &&
      other.pull == pull &&
      other.glowGlobal == glowGlobal;

  @override
  int get hashCode => Object.hashAll([
    enabled, dark, opaqueFill, tint, tintBlendMode, outlineColor, outlineWidth, radius, superellipse, shadow,
    sigma, saturation, refraction, lens, rim, brightness, magnify, lensBrightness, legibility, glowAt,
    glow, dpr, clipChild, pull, glowGlobal,
  ]);
}

class _LiquidGlassSurface extends SingleChildRenderObjectWidget {
  const _LiquidGlassSurface({
    required this.config,
    required this.goo,
    this.customPath,
    this.customBounds,
    this.customPills,
    this.customBlends,
    this.captureBounds,
    required super.child,
  });

  final _GlassConfig config;
  final GooShape? goo;
  final Path? customPath;
  final Rect? customBounds;
  final List<GlassPill>? customPills;
  final List<double>? customBlends;
  final Rect? captureBounds;

  @override
  _RenderLiquidGlass createRenderObject(BuildContext context) =>
      _RenderLiquidGlass(config, goo, customPath, customBounds, customPills, customBlends, captureBounds);

  @override
  void updateRenderObject(BuildContext context, _RenderLiquidGlass renderObject) {
    renderObject
      ..config = config
      ..goo = goo
      ..customPath = customPath
      ..customBounds = customBounds
      ..customPills = customPills
      ..customBlends = customBlends
      ..captureBounds = captureBounds;
  }
}

class _RenderLiquidGlass extends RenderProxyBox {
  _RenderLiquidGlass(
    this._config,
    this._goo,
    this._customPath,
    this._customBounds,
    this._customPills,
    this._customBlends,
    this._captureBounds,
  );

  Rect? _captureBounds;
  set captureBounds(Rect? value) {
    if (_captureBounds == value) return;
    _captureBounds = value;
    markNeedsPaint();
  }

  _GlassConfig _config;
  GooShape? _goo;
  Path? _customPath;
  Rect? _customBounds;
  List<GlassPill>? _customPills;
  List<double>? _customBlends;
  ui.FragmentShader? _shader;
  Path? _path;
  Size? _pathSize;
  Path? _shadowClip;
  (Path, Rect, double, double)? _shadowClipKey;
  final _clipPathHandle = LayerHandle<ClipPathLayer>();
  final _clipRseHandle = LayerHandle<ClipRSuperellipseLayer>();
  final _paneHandle = LayerHandle<_GlassPaneLayer>();

  set config(_GlassConfig value) {
    if (value == _config) return;
    final compositingChanged = value.enabled != _config.enabled;
    if (value.radius != _config.radius || value.superellipse != _config.superellipse || value.pull != _config.pull) {
      _path = null;
      _shadowClip = null;
      _shadowClipKey = null;
    }
    if (!value.refraction && _shader != null) {
      _shader!.dispose();
      _shader = null;
    }
    _config = value;
    if (compositingChanged) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  set goo(GooShape? value) {
    if (value == _goo) return;
    _goo = value;
    _path = null;
    _shadowClip = null;
    _shadowClipKey = null;
    markNeedsPaint();
  }

  set customPath(Path? value) {
    if (identical(value, _customPath)) return;
    _customPath = value;
    _path = null;
    _shadowClip = null;
    _shadowClipKey = null;
    markNeedsPaint();
  }

  set customBounds(Rect? value) {
    if (value == _customBounds) return;
    _customBounds = value;
    markNeedsPaint();
  }

  set customPills(List<GlassPill>? value) {
    if (listEquals(value, _customPills)) return;
    _customPills = value;
    markNeedsPaint();
  }

  set customBlends(List<double>? value) {
    if (listEquals(value, _customBlends)) return;
    _customBlends = value;
    markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => _config.enabled;

  @override
  bool get alwaysNeedsCompositing => _config.enabled;

  @override
  void dispose() {
    _shader?.dispose();
    _shader = null;
    _clipPathHandle.layer = null;
    _clipRseHandle.layer = null;
    _paneHandle.layer = null;
    super.dispose();
  }

  /// The outline of a single pane: its box, tugged towards a pressing finger.
  Rect get _paneRect => stretchRect(Offset.zero & size, _config.pull);

  Path get _shapePath {
    final custom = _customPath;
    if (custom != null) return custom;
    final goo = _goo;
    if (goo != null) return goo.path;
    if (_path != null && _pathSize == size) return _path!;
    _pathSize = size;
    final rect = _paneRect;
    return _path = _config.superellipse
        ? glassPath(rect, _config.radius)
        : (Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(math.min(_config.radius, rect.shortestSide / 2)))));
  }

  Rect get _shapeBounds => _customBounds ?? _customPath?.getBounds() ?? _goo?.bounds ?? _paneRect;

  double get _rimRadius {
    if (_customPath != null) return _config.radius;
    final goo = _goo;
    if (goo == null) return math.min(_config.radius, _paneRect.shortestSide / 2);
    return goo.pills.map((p) => p.effectiveRadius).reduce(math.min);
  }

  /// A single continuous-corner pane: drawn and clipped with the
  /// superellipse primitives, which Impeller renders (and blurs) analytically.
  RSuperellipse? get _superellipse =>
      _customPath == null && _goo == null && _config.superellipse ? glassShape(_paneRect, _config.radius) : null;

  /// Plain rounded rectangles (a pane without continuous corners, or pills
  /// that are not touching): also analytic. Null while drops are melting.
  List<RRect>? get _roundRects {
    if (_customPath != null) return null;
    final goo = _goo;
    if (goo != null) {
      if (goo.fused) return null;
      return [for (final p in goo.pills) RRect.fromRectAndRadius(p.rect, Radius.circular(p.effectiveRadius))];
    }
    if (_config.superellipse) return null;
    final rect = _paneRect;
    return [RRect.fromRectAndRadius(rect, Radius.circular(math.min(_config.radius, rect.shortestSide / 2)))];
  }

  void _drawShape(Canvas canvas, Paint paint, Path path) {
    final rse = _superellipse;
    if (rse != null) {
      canvas.drawRSuperellipse(rse, paint);
      return;
    }
    final rects = _roundRects;
    if (rects != null) {
      for (final r in rects) {
        canvas.drawRRect(r, paint);
      }
      return;
    }
    canvas.drawPath(path, paint);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty && _goo == null && _customPath == null) return;
    final c = _config;
    final path = _shapePath;
    final bounds = _shapeBounds;
    if (bounds.isEmpty) return;
    final rse = _superellipse;

    void body(PaintingContext context, Offset offset, Color fill, {required bool opaque}) {
      final canvas = context.canvas
        ..save()
        ..translate(offset.dx, offset.dy);
      _drawShape(
        canvas,
        Paint()
          ..color = fill
          ..blendMode = opaque ? BlendMode.srcOver : c.tintBlendMode,
        path,
      );
      _paintLight(canvas, path, bounds, opaque: opaque);
      canvas.restore();
      if (child != null && c.clipChild) context.paintChild(child!, offset);
    }

    void clipped(PaintingContext context, Offset offset, PaintingContextCallback painter) {
      if (rse != null) {
        _clipPathHandle.layer = null;
        _clipRseHandle.layer = context.pushClipRSuperellipse(
          needsCompositing,
          offset,
          bounds,
          rse,
          painter,
          clipBehavior: Clip.antiAlias,
          oldLayer: _clipRseHandle.layer,
        );
      } else {
        _clipRseHandle.layer = null;
        _clipPathHandle.layer = context.pushClipPath(
          needsCompositing,
          offset,
          bounds,
          path,
          painter,
          clipBehavior: Clip.antiAlias,
          oldLayer: _clipPathHandle.layer,
        );
      }
    }

    void foreground(PaintingContext context, Offset offset) {
      if (c.shadow.alpha > .002) {
        _paintShadow(context.canvas, offset, path, bounds);
      }
      clipped(context, offset, (context, at) => body(context, at, c.enabled ? c.tint : c.opaqueFill, opaque: !c.enabled));
      if (child != null && !c.clipChild) context.paintChild(child!, offset);
    }
    if (c.enabled) {
      final pane = _paneHandle.layer ??= _GlassPaneLayer();
      pane
        ..surface = this
        ..offset = offset;
      context.pushLayer(pane, foreground, offset);
    } else {
      _paneHandle.layer = null;
      foreground(context,offset);
    }
  }

  // ---- backdrop filter ----------------------------------------------------

  /// Saturation and gain, plus a linear stand-in for the shader's legibility
  /// tone mapping: dark glass scales the backdrop down, light glass lifts it.
  static List<double> _colorMatrix(double s, double gain, [double legibility = 0]) {
    const lr = 0.2126, lg = 0.7152, lb = 0.0722;
    final sr = (1 - s) * lr, sg = (1 - s) * lg, sb = (1 - s) * lb;
    final dim = legibility > 0 ? 1 - legibility * 0.62 : 1.0;
    final lift = legibility < 0 ? -legibility * 0.55 : 0.0;
    final k = gain * dim * (1 - lift);
    final offset = 255 * lift;
    return <double>[
      (sr + s) * k, sg * k, sb * k, 0, offset, //
      sr * k, (sg + s) * k, sb * k, 0, offset, //
      sr * k, sg * k, (sb + s) * k, 0, offset, //
      0, 0, 0, 1, 0, //
    ];
  }

  // A control may occupy an entire row while its closed glass is one button.
  Rect get _sampleEnvelope => _captureBounds?.expandToInclude(_shapeBounds) ?? _shapeBounds;

  ui.Picture _drawSample(_GlassSlot slot, ui.Image image) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final c = _config;
    final customPills = _customPills;
    final canUseShaderForShape =
        _customPath == null ||
        (customPills != null && customPills.isNotEmpty && customPills.length <= GooShape.maxPills);
    if (c.refraction && canUseShaderForShape) _shader ??= LiquidGlassEngine.createShader();
    final shader = c.refraction && canUseShaderForShape ? _shader : null;
    if (shader != null) {
      final m = slot.toHost.storage;
      final scale = slot.scale;
      final origin = slot.origin - slot.region.topLeft * scale;
      final w = image.width.toDouble(), h = image.height.toDouble();
      final pills = _customPath != null ? customPills! : (_goo?.pills ?? [GlassPill(_paneRect, c.radius)]);
      final blends = _customPath != null ? _customBlends : _goo?.blends;
      final shortest = pills.map((p) => p.rect.shortestSide).reduce(math.min);
      final bevel = math.min(shortest * 0.45, 20.0);
      Rect inner = Rect.zero;
      if (pills.length == 1) {
        final r = pills.first.effectiveRadius;
        final candidate = pills.first.rect.deflate(0.30 * r + bevel + 1.0);
        if (candidate.width > 0 && candidate.height > 0) inner = candidate;
      }
      final parameters = <double>[
        m[0] * scale / w,
        m[4] * scale / w,
        (m[12] * scale + origin.dx) / w,
        0,
        m[1] * scale / h,
        m[5] * scale / h,
        (m[13] * scale + origin.dy) / h,
        0,
        (slot.origin.dx + .5) / w,
        (slot.origin.dy + .5) / h,
        (slot.origin.dx + slot.width - .5) / w,
        (slot.origin.dy + slot.height - .5) / h,
        for (var i = 0; i < GooShape.maxPills; i++) ...[
          if (i < pills.length) ...[
            pills[i].rect.left,
            pills[i].rect.top,
            pills[i].rect.width,
            pills[i].rect.height,
          ] else ...[
            0,
            0,
            0,
            0,
          ],
        ],
        for (var i = 0; i < GooShape.maxPills; i++) i < pills.length ? pills[i].effectiveRadius : 0,
        for (var i = 0; i < GooShape.maxPills; i++) (blends != null && i < blends.length) ? blends[i] : 0,
        pills.length.toDouble(),
        math.min(9.0, shortest * 0.2) * c.lens,
        bevel,
        0.12,
        c.saturation,
        c.magnify,
        c.lensBrightness,
        kLiquidGlassDebugMode.toDouble(),
        c.legibility,
        inner.left,
        inner.top,
        inner.right,
        inner.bottom,
      ];
      for (var i = 0; i < parameters.length; i++) {
        shader.setFloat(i, parameters[i]);
      }
      shader.setImageSampler(0, image, filterQuality: FilterQuality.low);
      _drawShape(canvas, Paint()..shader = shader, _shapePath);
    } else {
      final inverse = Matrix4.tryInvert(slot.toHost);
      if (inverse != null) {
        canvas.clipPath(_shapePath);
        canvas.transform(inverse.storage);
        canvas.drawImageRect(
          image,
          slot.origin & Size(slot.region.width * slot.scale, slot.region.height * slot.scale),
          slot.region,
          Paint()
            ..filterQuality = FilterQuality.low
            ..colorFilter = ColorFilter.matrix(_colorMatrix(c.saturation, c.lensBrightness, c.legibility)),
        );
      }
    }
    return recorder.endRecording();
  }

  // External surfaces cannot be replayed into a Flutter picture. Let the
  // compositor frost the live pixels inside this pane in that case.
  void _addNativeFrost(ui.SceneBuilder builder, Offset offset) {
    final clip = builder.pushClipPath(_shapePath.shift(offset));
    final filter = builder.pushBackdropFilter(
      ui.ImageFilter.compose(
        outer: ColorFilter.matrix(_colorMatrix(_config.saturation, _config.lensBrightness, _config.legibility)),
        inner: ui.ImageFilter.blur(sigmaX: _config.sigma, sigmaY: _config.sigma, tileMode: TileMode.mirror),
      ),
    );
    builder.pop();
    builder.pop();
    filter.dispose();
    clip.dispose();
  }

  // ---- painting -------------------------------------------------------------

  void _paintShadow(Canvas canvas, Offset offset, Path path, Rect bounds) {
    final (:alpha, :blur, :dy) = _config.shadow;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    if (_config.enabled) {
      // Shadows only outside translucent glass so they never muddy the body;
      // reuse the cached even-odd clip path across hover/glow frames.
      final key = (path, bounds, blur, dy);
      var outside = _shadowClip;
      if (outside == null || _shadowClipKey != key) {
        outside = Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(bounds.inflate(blur * 3 + dy + 4))
          ..addPath(path, Offset.zero);
        _shadowClip = outside;
        _shadowClipKey = key;
      }
      canvas.clipPath(outside);
    }
    canvas.translate(0, dy);
    _drawShape(
      canvas,
      Paint()
        ..color = Colors.black.withValues(alpha: alpha)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur / 2),
      path,
    );
    canvas.restore();
  }

  /// Press light, finger glow and the added-light rim. The canvas is already
  /// clipped to [path], so strokes are drawn twice as wide and keep their
  /// inner half.
  (Rect, double, double)? _rimKey;
  Shader? _rimEdge, _rimTail;

  void _paintLight(Canvas canvas, Path path, Rect bounds, {required bool opaque}) {
    final c = _config;
    if (c.brightness > 1.001) {
      _drawShape(
        canvas,
        Paint()
          ..color = Colors.white.withValues(alpha: ((c.brightness - 1) * (c.dark ? 0.5 : 0.8)).clamp(0.0, 0.4))
          ..blendMode = BlendMode.plus,
        path,
      );
    }
    final at = c.glowAt ?? (c.glowGlobal == null ? null : globalToLocal(c.glowGlobal!));
    if (at != null && c.glow > 0.001) {
      final reach = 28.0 + bounds.shortestSide * 0.45;
      final peak = (c.dark ? 0.16 : 0.22) * c.glow;
      canvas.drawCircle(
        at,
        reach,
        Paint()
          ..blendMode = BlendMode.plus
          ..shader = ui.Gradient.radial(at, reach, [
            Colors.white.withValues(alpha: peak),
            Colors.white.withValues(alpha: peak * 0.35),
            Colors.white.withValues(alpha: 0),
          ], const [0, 0.45, 1]),
      );
    }
    if (c.rim <= 0 || bounds.isEmpty) return;
    final r = _rimRadius;
    final shine = (c.dark ? 0.24 : 0.20) * c.rim * (opaque ? 0.6 : 1);
    void stroke(double width, Paint paint) => _drawShape(
      canvas,
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = width,
      path,
    );

    // Two directional highlights share cached stop geometry across glow frames.
    final key = (bounds, r, shine);
    if (_rimKey != key) {
      _rimKey = key;
      _rimEdge = _bandShader(bounds, r, shine * 2.35);
      _rimTail = _bandShader(bounds, r, shine * .74);
    }
    stroke(
      4.6,
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = _rimTail,
    );
    stroke(
      1.75,
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = _rimEdge,
    );
    // Definition line: custom outline when given, otherwise dark in light mode / faint light in dark.
    if (c.outlineColor != null && c.outlineWidth > 0) {
      stroke(c.outlineWidth * 2, Paint()..color = c.outlineColor!);
    } else {
      stroke(
        1.2,
        Paint()
          ..color = c.dark ? Colors.white.withValues(alpha: 0.07 * c.rim) : Colors.black.withValues(alpha: 0.075 * c.rim),
      );
    }
  }

  /// Added light is strongest where the surface faces up or down (|n.y|^4),
  /// with the bottom a little dimmer.
  static Shader _bandShader(Rect rect, double r, double alpha) {
    final h = math.max(rect.height, 1.0);
    final band = (r / h).clamp(0.02, 0.5);
    final colors = <Color>[];
    final stops = <double>[];
    void add(double stop, double v) {
      stops.add(stop.clamp(0.0, 1.0));
      colors.add(Colors.white.withValues(alpha: (alpha * v).clamp(0.0, 1.0)));
    }

    for (var k = 0; k <= 6; k++) {
      final f = k / 6;
      add(band * f, (1 - f) * (1 - f) * (1 - f) * (1 - f));
    }
    for (var k = 6; k >= 0; k--) {
      final f = k / 6;
      add(1 - band * f, math.pow(1 - f, 4).toDouble() * 0.72);
    }
    return ui.Gradient.linear(rect.topCenter, rect.bottomCenter, colors, stops);
  }
}

/// The added-light rim and definition line every [LiquidGlass] pane carries,
/// for glass whose body is drawn elsewhere (the text-selection loupe shows a
/// magnified page that the viewer renders itself).
void paintGlassRim(Canvas canvas, RSuperellipse shape, {required bool dark, double strength = 1}) {
  final bounds = shape.outerRect;
  if (bounds.isEmpty) return;
  final r = math.min(shape.tlRadiusX, bounds.shortestSide / 2);
  final shine = (dark ? 0.24 : 0.20) * strength;
  canvas
    ..save()
    ..clipRSuperellipse(shape);
  void stroke(double width, Paint paint) => canvas.drawRSuperellipse(
    shape,
    paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = width,
  );
  stroke(
    4.6,
    Paint()
      ..blendMode = BlendMode.plus
      ..shader = _RenderLiquidGlass._bandShader(bounds, r, shine * .74),
  );
  stroke(
    1.75,
    Paint()
      ..blendMode = BlendMode.plus
      ..shader = _RenderLiquidGlass._bandShader(bounds, r, shine * 2.35),
  );
  stroke(
    1.2,
    Paint()
      ..color = dark ? Colors.white.withValues(alpha: 0.07 * strength) : Colors.black.withValues(alpha: 0.075 * strength),
  );
  canvas.restore();
}

/// The [GlassShadow.lens] drop shadow as box shadows, for widgets that cannot
/// host a glass pane.
List<BoxShadow> glassLensShadows({required bool dark}) => [
  BoxShadow(color: Colors.black.withValues(alpha: dark ? 0.36 : 0.16), blurRadius: 14, offset: const Offset(0, 8)),
];

// ---------------------------------------------------------------------------
// Shape helpers
// ---------------------------------------------------------------------------

RSuperellipse glassShape(Rect rect, double radius) {
  final r = math.min(radius, math.min(rect.width, rect.height) / 2);
  return RSuperellipse.fromRectAndRadius(rect, Radius.circular(math.max(0, r)));
}

Path glassPath(Rect rect, double radius) {
  final r = math.min(radius, math.min(rect.width, rect.height) / 2);
  return RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(math.max(0, r))).getOuterPath(rect);
}

