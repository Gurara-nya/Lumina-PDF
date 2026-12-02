import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'colors.dart';
import 'controls.dart';
import 'glass.dart';
import 'motion.dart';
import 'tokens.dart';

/// Passes the current surface depth down the tree so every surface can take
/// the level one step above what it sits on — the same row is white on a page
/// and gray inside a card, without call sites choosing colours.
class SurfaceScope extends InheritedWidget {
  const SurfaceScope({super.key, required this.level, required super.child});

  final SurfaceLevel level;

  static SurfaceLevel of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SurfaceScope>()?.level ?? SurfaceLevel.page;

  @override
  bool updateShouldNotify(SurfaceScope oldWidget) => oldWidget.level != level;
}

extension SurfaceContext on BuildContext {
  SurfaceLevel get surfaceLevel => SurfaceScope.of(this);

  SurfaceLevel get raisedSurfaceLevel {
    final l = SurfaceScope.of(this);
    return SurfaceLevel.values[(l.index + 1).clamp(0, SurfaceLevel.values.length - 1)];
  }
}

/// A filled surface (card, block, well) with continuous corners and Material
/// press feedback: a 10% state layer, plus the sparkle ink on Android.
///
/// When [liquid] is true, the card renders on a live [LiquidGlass] surface
/// with elastic swell, rubber-band tug and a finger-tracking specular sheen.
class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(Insets.cardPadding),
    this.radius = Corners.xl,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapUp,
    this.level,
    this.color,
    this.shadow = false,
    this.selected = false,
    this.liquid = false,
    this.alwaysInteractive = false,
    this.semanticLabel,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;

  /// Explicit level; by default one above the ambient level.
  final SurfaceLevel? level;
  final Color? color;
  final bool shadow;

  /// Draws a 1.5 dp primary ring (selection for standalone cards).
  final bool selected;

  /// Uses touch-responsive Liquid Glass material and elastic press physics.
  final bool liquid;

  /// Keeps touch/hover glass feedback active even without an [onTap] handler.
  final bool alwaysInteractive;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final lvl = level ?? context.raisedSurfaceLevel;
    final colors = context.colors;
    final fill = color ?? colors.level(lvl);
    final interactive = onTap != null || onLongPress != null || onSecondaryTapUp != null;
    if (liquid) {
      return _LiquidCardSurface(
        padding: padding,
        radius: radius,
        fill: fill,
        level: lvl,
        shadow: shadow,
        selected: selected,
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTapUp: onSecondaryTapUp,
        alwaysInteractive: alwaysInteractive,
        semanticLabel: semanticLabel,
        child: child,
      );
    }
    final shape = RoundedSuperellipseBorder(
      borderRadius: Corners.all(radius),
      side: selected ? BorderSide(color: context.scheme.primary, width: 1.6) : BorderSide.none,
    );
    Widget content = SurfaceScope(
      level: lvl,
      child: Padding(padding: padding, child: child),
    );
    final sink = interactive ? _SinkController() : null;
    if (interactive) {
      content = InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTapUp: onSecondaryTapUp,
        onHighlightChanged: sink!.set,
        customBorder: shape,
        child: content,
      );
    }
    Widget surface = Material(
      color: fill,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: content,
    );
    if (shadow) {
      surface = DecoratedBox(
        decoration: ShapeDecoration(
          shape: shape,
          shadows: [
            BoxShadow(
              color: Colors.black.withValues(alpha: colors.isDark ? 0.30 : 0.06),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: surface,
      );
    }
    if (sink != null) surface = _Sink(controller: sink, child: surface);
    if (semanticLabel != null) {
      surface = Semantics(label: semanticLabel, button: interactive, selected: selected, child: surface);
    }
    return surface;
  }
}

class _LiquidCardSurface extends StatelessWidget {
  const _LiquidCardSurface({
    required this.child,
    required this.padding,
    required this.radius,
    required this.fill,
    required this.level,
    required this.shadow,
    required this.selected,
    required this.alwaysInteractive,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapUp,
    this.semanticLabel,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color fill;
  final SurfaceLevel level;
  final bool shadow;
  final bool selected;
  final bool alwaysInteractive;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final scheme = context.scheme;
    final interactive = onTap != null || onLongPress != null || onSecondaryTapUp != null;
    final inner = SurfaceScope(
      level: level,
      child: Padding(padding: padding, child: child),
    );
    Widget card = ElasticPress(
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTapUp: onSecondaryTapUp,
      alwaysTrack: alwaysInteractive || interactive,
      pressedScale: 1.024,
      maxPull: 22,
      translateFactor: 0.16,
      builder: (context, press) {
        final p = press.clamp(0.0, 1.25);
        final p1 = p.clamp(0.0, 1.0);
        final scope = PressScope.maybeOf(context);
        final glow = scope?.glow ?? 0;
        final glassOn = GlassTheme.of(context).enabled;
        final tintOpacity = colors.isDark ? (0.76 - 0.10 * p1) : (0.82 - 0.10 * p1);
        return LiquidGlass(
          borderRadius: radius,
          variant: GlassVariant.thick,
          tint: fill,
          tintOpacity: tintOpacity,
          shadow: shadow ? GlassShadow.menu : GlassShadow.dock,
          shadowOpacity: (shadow ? 0.72 : 0.45) + 0.28 * p1,
          lensStrength: 0.85 + 0.75 * p1,
          rimStrength: 1.0 + 0.85 * p1 + 0.25 * glow,
          brightness: 1.0 + (colors.isDark ? 0.12 : 0.08) * p,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Material(type: MaterialType.transparency, child: inner),
              if (glassOn && (p1 > 0.005 || glow > 0.005 || selected))
                Positioned.fill(
                  child: IgnorePointer(
                    child: _CardSpecularOverlay(
                      radius: radius,
                      press: p1,
                      glow: glow,
                      glowGlobal: scope?.glowAt,
                      dark: colors.isDark,
                      accent: scheme.primary,
                      selected: selected,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
    if (semanticLabel != null) {
      card = Semantics(label: semanticLabel, button: interactive, selected: selected, child: card);
    }
    return card;
  }
}

/// Foreground optical liquid-glass sheen painted over a card (including covers)
/// so hover and touch produce an unmistakable refractive glass catchlight.
class _CardSpecularOverlay extends StatelessWidget {
  const _CardSpecularOverlay({
    required this.radius,
    required this.press,
    required this.glow,
    required this.glowGlobal,
    required this.dark,
    required this.accent,
    required this.selected,
  });

  final double radius;
  final double press;
  final double glow;
  final Offset? glowGlobal;
  final bool dark;
  final Color accent;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    Offset? localGlow;
    if (glowGlobal != null) {
      final box = context.findRenderObject() as RenderBox?;
      if (box != null && box.attached && box.hasSize) {
        localGlow = box.globalToLocal(glowGlobal!);
      }
    }
    return CustomPaint(
      painter: _CardSpecularPainter(
        radius: radius,
        press: press,
        glow: glow,
        localGlow: localGlow,
        dark: dark,
        accent: accent,
        selected: selected,
      ),
    );
  }
}

class _CardSpecularPainter extends CustomPainter {
  const _CardSpecularPainter({
    required this.radius,
    required this.press,
    required this.glow,
    required this.localGlow,
    required this.dark,
    required this.accent,
    required this.selected,
  });

  final double radius;
  final double press;
  final double glow;
  final Offset? localGlow;
  final bool dark;
  final Color accent;
  final bool selected;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final rse = glassShape(rect, radius);

    // Soft caustic glass flare following the finger / cursor.
    final at = localGlow;
    if (at != null && glow > 0.004) {
      final reach = math.max(96.0, size.longestSide * (0.58 + 0.14 * press));
      final peak = (dark ? 0.18 : 0.24) * glow * (0.55 + 0.45 * press);
      canvas.drawRSuperellipse(
        rse,
        Paint()
          ..blendMode = BlendMode.plus
          ..shader = ui.Gradient.radial(at, reach, [
            Colors.white.withValues(alpha: peak),
            Color.lerp(Colors.white, accent, 0.25)!.withValues(alpha: peak * 0.35),
            Colors.white.withValues(alpha: 0),
          ], const [0.0, 0.48, 1.0]),
      );
    }

    // Top-to-bottom glossy glass catchlight + Fresnel rim on press/hover.
    final strength = math.max(press, glow * 0.45);
    if (strength > 0.004) {
      final topSheen = (dark ? 0.10 : 0.14) * strength;
      canvas.drawRSuperellipse(
        rse,
        Paint()
          ..blendMode = BlendMode.plus
          ..shader = ui.Gradient.linear(
            rect.topLeft,
            rect.bottomRight,
            [
              Colors.white.withValues(alpha: topSheen),
              Colors.white.withValues(alpha: 0),
              accent.withValues(alpha: topSheen * 0.35),
            ],
            const [0.0, 0.48, 1.0],
          ),
      );
      canvas.drawRSuperellipse(
        rse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..blendMode = BlendMode.plus
          ..shader = ui.Gradient.linear(
            rect.topCenter,
            rect.bottomCenter,
            [
              Colors.white.withValues(alpha: (dark ? 0.42 : 0.56) * strength),
              Colors.white.withValues(alpha: (dark ? 0.08 : 0.12) * strength),
              Colors.white.withValues(alpha: (dark ? 0.22 : 0.30) * strength),
            ],
            const [0.0, 0.5, 1.0],
          ),
      );
    }

    if (selected) {
      canvas.drawRSuperellipse(
        rse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..color = accent,
      );
    }
  }

  @override
  bool shouldRepaint(_CardSpecularPainter old) =>
      old.radius != radius ||
      old.press != press ||
      old.glow != glow ||
      old.localGlow != localGlow ||
      old.dark != dark ||
      old.accent != accent ||
      old.selected != selected;
}

/// Carries a card's pressed state from its ink to the [_Sink] around it
/// (notifies on every report, so a rebuild mid-press cannot lose the release).
class _SinkController extends ChangeNotifier {
  bool pressed = false;

  void set(bool value) {
    pressed = value;
    notifyListeners();
  }
}

/// A pressed card sinks a little on a fast spring and rises back with a soft
/// bounce. Driven by the ink highlight, so a scroll that starts on the card
/// cancels it like the ripple.
class _Sink extends StatefulWidget {
  const _Sink({required this.controller, required this.child});

  final _SinkController controller;
  final Widget child;

  @override
  State<_Sink> createState() => _SinkState();
}

class _SinkState extends State<_Sink> with SingleTickerProviderStateMixin {
  static final _rise = SpringSpec.duration(380, bounce: 0.3);
  late final LiquidMotion _m = LiquidMotion(vsync: this);
  late final SpringValue _v = _m.spring(0, spec: LiquidSprings.press, epsilon: 0.0005);

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant _Sink oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  void _changed() {
    final down = widget.controller.pressed;
    _v.animateTo(down ? 1 : 0, down ? LiquidSprings.press : _rise);
    _m
      ..reduceMotion = Motion.reduced(context)
      ..kick();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _m.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _m,
      child: widget.child,
      // Always the same structure, so pressing never remounts the card
      // (which would cancel its ink and the tap).
      builder: (context, child) => Transform.scale(scale: 1 - 0.025 * _v.value, child: child),
    );
  }
}

/// A neutral rounded well holding an identifying glyph.
class IconWell extends StatelessWidget {
  const IconWell({
    super.key,
    required this.icon,
    this.size = 36,
    this.iconSize,
    this.color,
    this.background,
    this.radius,
  });

  final IconData icon;
  final double size;
  final double? iconSize;
  final Color? color;
  final Color? background;
  final double? radius;

  @override
  Widget build(BuildContext context) {
    final lvl = context.raisedSurfaceLevel;
    return Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        color: background ?? context.colors.level(lvl),
        shape: Corners.shape(radius ?? size * 0.32),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: iconSize ?? size * 0.52, color: color ?? context.scheme.onSurfaceVariant),
    );
  }
}

/// Small uppercase-free section label above grouped content.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing, this.padding});

  final String text;
  final Widget? trailing;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding ?? const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: context.text.titleSmall?.copyWith(
                color: context.scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// iOS inset-grouped list section: rows share one card, separated by
/// hairlines inset from the leading edge.
class GroupedSection extends StatelessWidget {
  const GroupedSection({
    super.key,
    required this.children,
    this.title,
    this.footer,
    this.titlePadding,
    this.dividerIndent = 60,
  });

  final List<Widget> children;
  final String? title;
  final String? footer;
  final EdgeInsetsGeometry? titlePadding;
  final double dividerIndent;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      rows.add(children[i]);
      if (i < children.length - 1) {
        rows.add(Padding(
          padding: EdgeInsets.only(left: dividerIndent),
          child: Divider(height: 0.5, thickness: 0.5, color: context.colors.divider),
        ));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null) SectionLabel(title!, padding: titlePadding),
        Panel(
          padding: EdgeInsets.zero,
          radius: Corners.group,
          child: Column(children: rows),
        ),
        if (footer != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Text(footer!, style: context.text.bodySmall?.copyWith(height: 1.45)),
          ),
      ],
    );
  }
}

/// A row inside [GroupedSection].
class GroupRow extends StatelessWidget {
  const GroupRow({
    super.key,
    required this.title,
    this.icon,
    this.iconColor,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.destructive = false,
    this.showChevron,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    this.minHeight = 58,
  });

  final String title;
  final IconData? icon;
  final Color? iconColor;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool destructive;
  final bool? showChevron;
  final EdgeInsetsGeometry padding;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final color = destructive ? context.colors.destructive : scheme.onSurface;
    final chevron = showChevron ?? (onTap != null && trailing == null);
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: Padding(
          padding: padding,
          child: Row(
            children: [
              if (icon != null) ...[
                IconWell(icon: icon!, size: 34, color: iconColor ?? (destructive ? color : null)),
                const SizedBox(width: 16),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, style: context.text.bodyLarge?.copyWith(color: color)),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(subtitle!, style: context.text.bodySmall?.copyWith(height: 1.35)),
                      ),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 12), trailing!],
              if (chevron) ...[
                const SizedBox(width: 6),
                Icon(Icons.chevron_right_rounded, size: 20, color: scheme.onSurfaceVariant.withValues(alpha: 0.6)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
