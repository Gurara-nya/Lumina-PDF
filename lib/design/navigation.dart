import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'colors.dart';
import 'controls.dart';
import 'glass.dart';
import 'motion.dart';
import 'tokens.dart';

/// Builds one option of a [LiquidSelector]. [emphasis] is how much of the
/// selection sits on it (0–1); [magnify] is the scale the lens gives it.
typedef LiquidOptionBuilder = Widget Function(BuildContext context, int index, double emphasis, double magnify);

/// A row of options with a liquid selection, shared by the tab dock and the
/// reader's tool capsule. Draw it over (not inside) its glass bar so the lens
/// can grow past the bar's edge.
///
/// At rest a tinted platter marks the current option. Touch it and the
/// platter lifts into a clear glass lens that grows past the bar, follows the
/// finger like a drop of liquid (stretching with its speed, wobbling when it
/// stops) and magnifies the option it passes over. Let go and it drops onto
/// the nearest option — or wherever a fling was heading.
class LiquidSelector extends StatefulWidget {
  const LiquidSelector({
    super.key,
    required this.count,
    required this.selectedIndex,
    required this.onSelected,
    required this.itemBuilder,
    required this.height,
    this.padding = 4,
    this.platterColor,
    this.lensGrowth = 8,
    this.magnify = 0.16,
    this.platterOpacity = 1,
  });

  final int count;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final LiquidOptionBuilder itemBuilder;
  final double height;
  final double padding;
  final Color? platterColor;

  /// How far the lifted lens grows past the platter on each side.
  final double lensGrowth;

  /// Extra scale of the option under the lifted lens.
  final double magnify;

  /// Fades the resting platter (e.g. while the bar folds away).
  final double platterOpacity;

  @override
  State<LiquidSelector> createState() => _LiquidSelectorState();
}

class _LiquidSelectorState extends State<LiquidSelector> with SingleTickerProviderStateMixin {
  late final LiquidMotion _m = LiquidMotion(vsync: this, beforeStep: _couple);

  /// Lens centre, in options.
  late final SpringValue _x = _m.spring(widget.selectedIndex.toDouble(), spec: LiquidSprings.travel, epsilon: 0.0005);
  late final SpringValue _lift = _m.spring(0, spec: LiquidSprings.lift);
  late final SpringValue _jelly = _m.spring(0, spec: LiquidSprings.jelly);
  late final SpringValue _glow = _m.spring(0, spec: LiquidSprings.glowIn);

  /// The hover platter, in options: it glides from option to option.
  late final GlidingHighlight _hover = GlidingHighlight(_m, epsilon: 0.001);
  bool _dragging = false;
  double _dragX = 0;
  Offset? _touch;
  int? _hoverIndex;
  Timer? _drop;
  double _itemW = 1;

  int get _last => widget.count - 1;

  /// Stretch follows the lens's speed, in lens widths per second.
  void _couple(double dt) {
    _jelly.animateTo((_x.velocity.abs() / 3).clamp(0.0, 1.0));
  }

  @override
  void didUpdateWidget(covariant LiquidSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && (_x.target - widget.selectedIndex).abs() > 0.001) {
      _x.animateTo(widget.selectedIndex.toDouble(), LiquidSprings.travel);
      _m.kick();
    }
    if (oldWidget.selectedIndex != widget.selectedIndex && _hoverIndex != null) _hoverOver(_hoverIndex);
  }

  /// Glides the hover platter to option [i] (null: the pointer left). Over
  /// the chosen option it fades, since the resting platter marks it.
  void _hoverOver(int? i) {
    _hoverIndex = i;
    if (i == null) {
      _hover.leave();
    } else {
      _hover.moveTo(i.toDouble(), i + 1.0, strength: i == widget.selectedIndex ? 0 : 1);
    }
  }

  @override
  void dispose() {
    _drop?.cancel();
    _m.dispose();
    super.dispose();
  }

  double _slot(double dx) => (dx - widget.padding - _itemW / 2) / _itemW;

  void _raise(Offset at) {
    _drop?.cancel();
    _touch = at;
    _lift.animateTo(1, LiquidSprings.press);
    _glow.animateTo(1, LiquidSprings.glowIn);
    _m.kick();
  }

  void _lower({Duration delay = Duration.zero}) {
    void drop() {
      if (!mounted) return;
      _lift.animateTo(0, LiquidSprings.lift);
      _glow.animateTo(0, LiquidSprings.glowOut);
      _m.kick();
    }

    _drop?.cancel();
    if (delay == Duration.zero) {
      drop();
    } else {
      _drop = Timer(delay, drop);
    }
  }

  void _go(int i, SpringSpec spring) {
    _x.animateTo(i.toDouble(), spring);
    _m.kick();
    if (i != widget.selectedIndex) {
      lightHaptic();
      widget.onSelected(i);
    }
  }

  void _follow() {
    final inside = _dragX.clamp(0.0, _last.toDouble());
    _x.animateTo(inside + rubberBand(_dragX - inside, 0.42), LiquidSprings.follow);
    _m.kick();
  }

  int? _pointer;
  bool _tapHandled = false;

  @override
  Widget build(BuildContext context) {
    _m.reduceMotion = Motion.reduced(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        _itemW = (width - widget.padding * 2) / widget.count;
        return MouseRegion(
          onHover: (e) {
            final i = _slot(e.localPosition.dx).round().clamp(0, _last);
            if (i != _hoverIndex) _hoverOver(i);
          },
          onExit: (_) => _hoverOver(null),
          child: Listener(
            onPointerDown: (e) {
              if (_pointer != null || (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryMouseButton)) return;
              _pointer = e.pointer;
              _tapHandled = false;
              lightHaptic();
              _raise(e.localPosition);
            },
            onPointerUp: (e) {
              if (_pointer != e.pointer) return;
              _pointer = null;
              scheduleMicrotask(() {
                if (!mounted || _pointer != null || _dragging || _tapHandled) return;
                _lower();
              });
            },
            onPointerCancel: (e) {
              if (_pointer != e.pointer) return;
              _pointer = null;
              if (!_dragging) _lower();
            },
            child: RawGestureDetector(
              behavior: HitTestBehavior.opaque,
              gestures: {
                TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                  () => TapGestureRecognizer(
                    debugOwner: this,
                    preAcceptSlopTolerance: kLiquidTapSlop,
                    postAcceptSlopTolerance: kLiquidTapSlop,
                  ),
                  (r) => r.onTapUp = (d) {
                    _tapHandled = true;
                    _go(_slot(d.localPosition.dx).round().clamp(0, _last), LiquidSprings.travel);
                    _lower(delay: const Duration(milliseconds: 140));
                  },
                ),
                PanGestureRecognizer: GestureRecognizerFactoryWithHandlers<PanGestureRecognizer>(
                  () => PanGestureRecognizer(debugOwner: this),
                  (r) => r
                    ..onStart = (d) {
                      _dragging = true;
                      _dragX = _slot(d.localPosition.dx);
                      _raise(d.localPosition);
                      _follow();
                    }
                    ..onUpdate = (d) {
                      _dragX += d.delta.dx / _itemW;
                      _touch = d.localPosition;
                      _follow();
                    }
                    ..onEnd = (d) {
                      _dragging = false;
                      final v = d.velocity.pixelsPerSecond.dx / _itemW;
                      _go((_x.value + v * 0.1).round().clamp(0, _last), LiquidSprings.settle);
                      _lower();
                    }
                    ..onCancel = () {
                      _dragging = false;
                      _go(widget.selectedIndex, LiquidSprings.settle);
                      _lower();
                    },
                ),
              },
              child: SizedBox(
                width: width,
                height: widget.height,
                child: AnimatedBuilder(animation: _m, builder: (context, _) => _paint(context)),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _paint(BuildContext context) {
    final scheme = context.scheme;
    final colors = context.colors;
    final glass = GlassTheme.of(context);
    final n = widget.count;
    final pad = widget.padding;
    final h = widget.height;
    final itemW = _itemW;
    final x = _x.value;
    final lift = _lift.value.clamp(0.0, 1.25);
    final up = lift.clamp(0.0, 1.0);
    final j = _jelly.value.clamp(-0.75, 1.0);
    final restH = h - pad * 2;
    final grow = widget.lensGrowth * lift;
    final lens = Rect.fromCenter(
      center: Offset(pad + x * itemW + itemW / 2, h / 2),
      width: (itemW + grow * 2) * (1 + 0.2 * j),
      height: (restH + grow * 2) * (1 - 0.18 * j),
    );
    final platter =
        widget.platterColor ??
        (glass.enabled
            ? Color.alphaBlend(
                scheme.secondary.withValues(alpha: 0.10),
                colors.isDark ? Colors.black.withValues(alpha: 0.28) : Colors.white.withValues(alpha: 0.55),
              )
            : colors.level(SurfaceLevel.inset));
    final touch = _touch;
    // The hover platter makes way for a lifted lens.
    final hv = _hover.alpha.value.clamp(0.0, 1.0) * (1 - up * 2).clamp(0.0, 1.0);
    final hs = _hover.start.value, he = _hover.end.value;
    final hoverCentre = (hs + he) / 2 - .5;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (hv > 0.004)
          Positioned(
            key: const ValueKey('hover platter'),
            left: pad + hs * itemW + 3 * (1 - hv),
            top: pad + 3 * (1 - hv),
            width: math.max(0.0, (he - hs) * itemW - 6 * (1 - hv)),
            height: restH - 6 * (1 - hv),
            child: Opacity(
              opacity: (hv * 0.4).clamp(0.0, 1.0),
              child: DecoratedBox(
                decoration: ShapeDecoration(color: platter, shape: const StadiumBorder()),
              ),
            ),
          ),
        // Resting platter: fades as the lens lifts off it.
        if (up < 0.999 && widget.platterOpacity > 0.001)
          Positioned.fromRect(
            rect: lens,
            child: Opacity(
              opacity: ((1 - up) * widget.platterOpacity).clamp(0.0, 1.0),
              child: DecoratedBox(
                decoration: ShapeDecoration(color: platter, shape: const StadiumBorder()),
              ),
            ),
          ),
        if (up > 0.01)
          Positioned.fromRect(
            rect: lens,
            child: IgnorePointer(
              child: LiquidGlass(
                borderRadius: lens.shortestSide / 2,
                variant: GlassVariant.selectionLens,
                tint: Colors.white,
                tintOpacity: (colors.isDark ? 0.05 : 0.10) * up,
                shadow: GlassShadow.lens,
                shadowOpacity: up,
                lensStrength: 1.6,
                magnify: 0.10 * up,
                lensBrightness: colors.isDark ? 1 + 0.33 * up : 1 + 0.04 * up,
                glowAt: touch == null ? null : touch - lens.topLeft,
                glow: _glow.value,
                grouped: false,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        // Options sit above the lens; the one beneath it is magnified.
        Row(
          children: [
            SizedBox(width: pad),
            for (var i = 0; i < n; i++)
              SizedBox(
                width: itemW,
                height: h,
                child: widget.itemBuilder(
                  context,
                  i,
                  (1 - (x - i).abs()).clamp(0.0, 1.0),
                  1 + widget.magnify * up * (1 - (x - i).abs()).clamp(0.0, 1.0) + 0.04 * hv * (1 - (hoverCentre - i).abs()).clamp(0.0, 1.0),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class NavDestination {
  const NavDestination({required this.icon, required this.activeIcon, required this.label, this.badge});

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final int? badge;
}

/// The floating glass tab bar (a [LiquidSelector] over a glass platter).
///
/// [minimized] drains the bar into a small drop around the current tab (the
/// other tabs fade as the glass pulls in towards it); a tap pours it back.
class NavigationDock extends StatefulWidget {
  const NavigationDock({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
    this.minimized = false,
    this.onExpand,
  });

  final List<NavDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool minimized;
  final VoidCallback? onExpand;

  @override
  State<NavigationDock> createState() => _NavigationDockState();
}

class _NavigationDockState extends State<NavigationDock> with SingleTickerProviderStateMixin {
  static final _fold = SpringSpec.duration(460, bounce: 0.22);
  static final _unfold = SpringSpec.duration(520, bounce: 0.28);
  late final LiquidMotion _m = LiquidMotion(vsync: this);
  late final SpringValue _min = _m.spring(widget.minimized ? 1 : 0, spec: _fold, epsilon: 0.0005);

  @override
  void didUpdateWidget(covariant NavigationDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.minimized != widget.minimized) {
      _min.animateTo(widget.minimized ? 1 : 0, widget.minimized ? _fold : _unfold);
      _m
        ..reduceMotion = Motion.reduced(context)
        ..kick();
    }
  }

  @override
  void dispose() {
    _m.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final destinations = widget.destinations;
    final n = destinations.length;
    final size = MediaQuery.sizeOf(context);
    final mediaPad = MediaQuery.paddingOf(context);
    final screenW = size.width - mediaPad.horizontal;
    final landscapePhone = size.height < 500;
    final bottom = math.max(mediaPad.bottom, landscapePhone ? 6.0 : 12.0) + (landscapePhone ? 4 : 9);
    const h = Insets.dockHeight;
    const pad = 4.0;
    final barW = math.min(n <= 3 ? n * 86.0 + pad * 2 : 398.0, screenW - Insets.dockMargin * 2);
    final itemW = (barW - pad * 2) / n;
    return RepaintBoundary(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Center(
          heightFactor: 1,
          child: SizedBox(
            width: barW,
            height: h,
            child: AnimatedBuilder(
              animation: _m,
              builder: (context, _) {
                final m = _min.value.clamp(-0.1, 1.1);
                final m1 = m.clamp(0.0, 1.0);
                final full = Rect.fromLTWH(0, 0, barW, h);
                final selected = Rect.fromLTWH(pad + widget.selectedIndex * itemW, 0, itemW, h);
                final drop = Rect.fromCenter(center: selected.center, width: h + 6, height: h - 2);
                final glass = Rect.lerp(full, drop, m)!;
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fromRect(
                      rect: glass,
                      child: LiquidGlass(
                        borderRadius: glass.height / 2,
                        variant: GlassVariant.regular,
                        shadow: GlassShadow.dock,
                        grouped: false,
                        child: const SizedBox.expand(),
                      ),
                    ),
                    Positioned.fill(
                      child: IgnorePointer(
                        ignoring: m1 > 0.4,
                        child: LiquidSelector(
                          count: n,
                          selectedIndex: widget.selectedIndex,
                          onSelected: widget.onSelected,
                          height: h,
                          platterOpacity: 1 - m1,
                          itemBuilder: (context, i, emphasis, magnify) {
                            final fade = i == widget.selectedIndex ? 1.0 : (1 - m1 * 1.6).clamp(0.0, 1.0);
                            return Opacity(
                              opacity: fade,
                              child: _DockItem(
                                destination: destinations[i],
                                selected: widget.selectedIndex == i,
                                onTap: () => widget.onSelected(i),
                                emphasis: emphasis,
                                magnify: magnify * (1 - 0.12 * m1 * (i == widget.selectedIndex ? 0 : 1)),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    if (m1 > 0.4)
                      Positioned.fromRect(
                        rect: glass,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            lightHaptic();
                            widget.onExpand?.call();
                          },
                          child: const MouseRegion(cursor: SystemMouseCursors.click),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _DockItem extends StatelessWidget {
  const _DockItem({required this.destination, required this.selected, required this.onTap, required this.emphasis, required this.magnify});

  final NavDestination destination;
  final bool selected;
  final VoidCallback onTap;
  final double emphasis;
  final double magnify;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final color = Color.lerp(scheme.onSurface, scheme.primary, emphasis)!;
    return Semantics(
      button: true,
      selected: selected,
      onTap: onTap,
      excludeSemantics: true,
      label: destination.label,
      value: (destination.badge ?? 0) > 0 ? destination.badge.toString() : null,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Transform.scale(
          scale: magnify,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  EmphasisIcon(destination.icon, activeIcon: destination.activeIcon, emphasis: emphasis, size: 23, color: color),
                  if ((destination.badge ?? 0) > 0) Positioned(right: -10, top: -6, child: CountBadge(count: destination.badge!)),
                ],
              ),
              const SizedBox(height: 3),
              EmphasisText(
                destination.label,
                emphasis: emphasis,
                strong: FontWeight.w600,
                textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.2),
                style: TextStyle(fontSize: 10.5, color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
