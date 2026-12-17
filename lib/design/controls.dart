import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'colors.dart';
import 'glass.dart';
import 'motion.dart';
import 'surface.dart';
import 'tokens.dart';

void lightHaptic() {
  if (Platform.isAndroid) HapticFeedback.selectionClick();
}

/// How far (logical px) a finger may wander off a pressed control and still
/// count as a tap. Generous, so a tug that stretches the glass still clicks;
/// dragging even further keeps stretching the glass without cancelling the
/// drag until the pointer is lifted.
const double kLiquidTapSlop = 64;

/// A tap recognizer that tolerates [kLiquidTapSlop] of travel.
GestureRecognizerFactory<TapGestureRecognizer> liquidTapRecognizer(
  Object owner, {
  required VoidCallback? onTap,
  VoidCallback? onTapCancel,
  GestureTapUpCallback? onSecondaryTapUp,
}) {
  return GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
    () => TapGestureRecognizer(debugOwner: owner, preAcceptSlopTolerance: kLiquidTapSlop, postAcceptSlopTolerance: kLiquidTapSlop),
    (r) => r
      ..onTap = onTap
      ..onTapCancel = onTapCancel
      ..onSecondaryTapUp = onSecondaryTapUp,
  );
}

/// The iOS 26 "swell and tug": a glass control grows under the finger, the
/// glass stretches towards the finger as it drags (rubber-banded), and on
/// release it settles back with a jelly wobble. A hovering mouse lights the
/// glass softly where it points.
///
/// Glass inside the control follows through [PressScope] automatically.
class ElasticPress extends StatefulWidget {
  const ElasticPress({
    super.key,
    required this.builder,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapUp,
    this.pressedScale = 1.12,
    this.enabled = true,
    this.haptic = true,
    this.cursor = SystemMouseCursors.click,
    this.stretch = true,
    this.maxPull,
    this.translateFactor = 0.22,
    this.alwaysTrack = false,
  });

  /// [press] is 0 at rest and 1 when fully pressed (may overshoot).
  final Widget Function(BuildContext context, double press) builder;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;
  final double pressedScale;
  final bool enabled;
  final bool haptic;
  final MouseCursor cursor;

  /// Let the glass be tugged towards a dragging finger.
  final bool stretch;

  /// Upper rubber-band limit (logical px). Defaults to a generous reach so
  /// controls can be dragged far without snapping back prematurely.
  final double? maxPull;

  /// Fraction of [PressPull.pull] applied as translation to the control body.
  final double translateFactor;

  /// Track press/hover/stretch feedback even when no tap callback is wired.
  final bool alwaysTrack;

  @override
  State<ElasticPress> createState() => _ElasticPressState();
}

class _ElasticPressState extends State<ElasticPress> with SingleTickerProviderStateMixin {
  late final LiquidMotion _m = LiquidMotion(vsync: this);
  late final SpringValue _press = _m.spring(0, spec: LiquidSprings.press);
  late final SpringValue _px = _m.spring(0, spec: LiquidSprings.follow, epsilon: 0.01);
  late final SpringValue _py = _m.spring(0, spec: LiquidSprings.follow, epsilon: 0.01);
  late final SpringValue _glow = _m.spring(0, spec: LiquidSprings.glowIn);
  static final _settle = SpringSpec.duration(420, bounce: 0.34);
  Offset? _origin;
  Offset? _finger;
  int? _pointer;
  bool _tracking = false;
  bool _hovering = false;
  double _limit = 24;
  ScrollPosition? _scrollPosition;
  double _scrollStart = 0;

  bool get _hasAction => widget.onTap != null || widget.onLongPress != null || widget.onSecondaryTapUp != null;
  bool get _enabled => widget.enabled && (_hasAction || widget.alwaysTrack);

  @override
  void dispose() {
    // Pointer up/cancel can still be delivered to the original hit-test path.
    _pointer = null;
    _tracking = false;
    _detachScroll();
    _m.dispose();
    super.dispose();
  }

  void _attachScroll() {
    _detachScroll();
    final pos = Scrollable.maybeOf(context)?.position;
    if (pos == null) return;
    _scrollPosition = pos;
    _scrollStart = pos.pixels;
    pos.addListener(_onScrollChanged);
  }

  void _detachScroll() {
    _scrollPosition?.removeListener(_onScrollChanged);
    _scrollPosition = null;
  }

  void _onScrollChanged() {
    final pos = _scrollPosition;
    if (!_tracking || pos == null) return;
    if ((pos.pixels - _scrollStart).abs() > 8.0) _release();
  }

  void _down(PointerDownEvent e) {
    if (!_enabled || _pointer != null) return;
    if (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryMouseButton) return;
    if (widget.haptic && _hasAction) lightHaptic();
    final box = context.findRenderObject() as RenderBox?;
    final short = (box?.hasSize ?? false) ? box!.size.shortestSide : 44.0;
    final cap = widget.maxPull ?? 38.0;
    _limit = (short * 0.72).clamp(16.0, cap);
    _pointer = e.pointer;
    _origin = e.position;
    _finger = e.position;
    _tracking = true;
    _attachScroll();
    _press.animateTo(1, LiquidSprings.press);
    _glow.animateTo(1, LiquidSprings.glowIn);
    _m
      ..reduceMotion = Motion.reduced(context)
      ..kick();
  }

  void _move(PointerMoveEvent e) {
    if (!_tracking || _pointer != e.pointer) return;
    _finger = e.position;
    if (widget.stretch) {
      final d = e.position - _origin!;
      _px.animateTo(rubberBand(d.dx, _limit), LiquidSprings.follow);
      _py.animateTo(rubberBand(d.dy, _limit), LiquidSprings.follow);
    }
    _m.kick();
  }

  void _upOrCancel(PointerEvent e) {
    if (_pointer != e.pointer) return;
    _release();
  }

  void _release() {
    _pointer = null;
    _detachScroll();
    if (!_tracking) return;
    _tracking = false;
    _press.animateTo(0, _settle);
    _px.animateTo(0, LiquidSprings.jelly);
    _py.animateTo(0, LiquidSprings.jelly);
    _glow.animateTo(_hovering ? 0.3 : 0, LiquidSprings.glowOut);
    _m.kick();
  }

  void _hover(PointerHoverEvent e) {
    if (!_enabled || _tracking) return;
    _hovering = true;
    _finger = e.position;
    _glow.animateTo(0.3, LiquidSprings.hover);
    _m.kick();
  }

  void _exit(PointerExitEvent e) {
    _hovering = false;
    if (_tracking) return;
    _glow.animateTo(0, LiquidSprings.glowOut);
    _m.kick();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _enabled;
    final clickable = widget.enabled && _hasAction;
    return MouseRegion(
      cursor: clickable ? widget.cursor : SystemMouseCursors.basic,
      onHover: enabled ? _hover : null,
      onExit: _exit,
      child: Listener(
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _upOrCancel,
        onPointerCancel: _upOrCancel,
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            if (clickable) TapGestureRecognizer: liquidTapRecognizer(this, onTap: widget.onTap, onSecondaryTapUp: widget.onSecondaryTapUp),
            if (clickable && widget.onLongPress != null)
              LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(debugOwner: this),
                (r) => r.onLongPress = widget.onLongPress,
              ),
          },
          child: AnimatedBuilder(
            animation: _m,
            builder: (context, _) {
              final p = _press.value;
              final pull = Offset(_px.value, _py.value);
              return PressScope(
                data: PressPull(pull: pull, glowAt: _finger, glow: _glow.value),
                child: Transform.translate(
                  offset: pull * widget.translateFactor,
                  child: Transform.scale(
                    scale: 1 + (widget.pressedScale - 1) * p,
                    child: Builder(builder: (c) => widget.builder(c, p)),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Circular or capsule glass button (bar buttons, floating actions).
class GlassButton extends StatelessWidget {
  const GlassButton({
    super.key,
    this.icon,
    this.label,
    this.onPressed,
    this.onMenu,
    this.tooltip,
    this.size,
    this.prominent = false,
    this.selected = false,
    this.badge,
    this.iconColor,
    this.onLongPress,
    this.variant = GlassVariant.clear,
    this.shadow = GlassShadow.button,
  }) : assert(icon != null || label != null);

  final IconData? icon;
  final String? label;
  final VoidCallback? onPressed;
  final GlassMenuOpener? onMenu;
  final VoidCallback? onLongPress;
  final String? tooltip;
  final double? size;

  /// Tinted with the accent (the one primary action of a screen).
  final bool prominent;
  final bool selected;
  final int? badge;
  final Color? iconColor;
  final GlassVariant variant;
  final GlassShadow shadow;

  @override
  Widget build(BuildContext context) {
    final s = size ?? context.barButtonSize;
    final scheme = context.scheme;
    final enabled = onPressed != null || onMenu != null;
    final tinted = prominent || selected;
    final fg = iconColor ?? (tinted ? scheme.onPrimary : scheme.onSurface);
    BuildContext? visual;
    void open([GlassMenuDrag? drag]) {
      final source = visual;
      if (source != null && source.mounted) onMenu?.call(source, drag);
    }

    Widget button = ElasticPress(
      onTap: onMenu == null ? onPressed : open,
      onLongPress: onLongPress,
      enabled: enabled,
      builder: (context, press) {
        final content = label == null
            ? SizedBox(
                width: s,
                height: s,
                child: Icon(icon, size: s * 0.46, color: fg),
              )
            : SizedBox(
                height: s,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: s * 0.36),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (icon != null) ...[Icon(icon, size: s * 0.42, color: fg), SizedBox(width: s * 0.14)],
                      Text(
                        label!,
                        style: context.text.labelLarge?.copyWith(color: fg, fontSize: s * 0.34),
                      ),
                    ],
                  ),
                ),
              );
        final glass = LiquidGlass(
          borderRadius: s / 2,
          variant: variant,
          tint: tinted ? scheme.primary : null,
          brightness: 1 + (tinted ? 0.10 : 0.30) * press.clamp(0.0, 1.2),
          shadow: shadow,
          child: onMenu == null ? content : MenuSourceGlyph(child: content),
        );
        if (onMenu == null) return glass;
        return Builder(
          builder: (inside) {
            visual = inside;
            return glass;
          },
        );
      },
    );
    if (!enabled) button = Opacity(opacity: 0.45, child: button);
    if (badge != null && badge! > 0) {
      button = Stack(
        clipBehavior: Clip.none,
        children: [
          button,
          Positioned(top: -3, right: -3, child: CountBadge(count: badge!)),
        ],
      );
    }
    if (onMenu != null) {
      button = MenuSource(
        material: (variant: variant, shadow: shadow, tint: tinted ? scheme.primary : null),
        child: MenuHoldGesture(onStart: open, child: button),
      );
    }
    if (tooltip != null) {
      button = Tooltip(message: tooltip!, triggerMode: onMenu == null ? null : TooltipTriggerMode.manual, child: button);
    }
    return Semantics(button: true, label: tooltip ?? label, enabled: enabled, child: button);
  }
}

class CountBadge extends StatelessWidget {
  const CountBadge({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
      padding: const EdgeInsets.symmetric(horizontal: 5),
      decoration: ShapeDecoration(color: scheme.primary, shape: const StadiumBorder()),
      alignment: Alignment.center,
      child: Text(
        count > 99 ? '99+' : '$count',
        style: TextStyle(color: scheme.onPrimary, fontSize: 10.5, fontWeight: FontWeight.w700, height: 1.1),
      ),
    );
  }
}

/// The pointer that opened a menu stays with the trigger until it is released.
class GlassMenuDrag {
  GlassMenuDrag(this.origin);
  final Offset origin;
  ValueChanged<Offset>? move;
  ValueChanged<Offset>? end;
  VoidCallback? cancel;

  void detach() {
    move = null;
    end = null;
    cancel = null;
  }
}

typedef GlassMenuOpener = void Function(BuildContext anchor, [GlassMenuDrag? drag]);

class MenuHoldGesture extends StatefulWidget {
  const MenuHoldGesture({super.key, required this.onStart, required this.child});
  final ValueChanged<GlassMenuDrag> onStart;
  final Widget child;

  @override
  State<MenuHoldGesture> createState() => _MenuHoldGestureState();
}

class _MenuHoldGestureState extends State<MenuHoldGesture> {
  GlassMenuDrag? _drag;
  int? _pointer;

  void _cancel() {
    _drag?.cancel?.call();
    _drag = null;
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (e) => _pointer ??= e.pointer,
    onPointerUp: (e) {
      if (_pointer == e.pointer) _pointer = null;
    },
    onPointerCancel: (e) {
      if (_pointer == e.pointer) {
        _pointer = null;
        _cancel();
      }
    },
    child: GestureDetector(
      excludeFromSemantics: true,
      onLongPressStart: (d) {
        final drag = GlassMenuDrag(d.globalPosition);
        _drag = drag;
        widget.onStart(drag);
      },
      onLongPressMoveUpdate: (d) => _drag?.move?.call(d.globalPosition),
      onLongPressEnd: (d) {
        final drag = _drag;
        _drag = null;
        drag?.end?.call(d.globalPosition);
      },
      child: widget.child,
    ),
  );
}

/// A menu trigger for rows that already supply their own surface.
class MenuIconButton extends StatelessWidget {
  const MenuIconButton({super.key, required this.icon, required this.label, required this.onMenu, this.compact = false});
  final IconData icon;
  final String label;
  final GlassMenuOpener onMenu;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final dim = compact ? 34.0 : 40.0;
    return Tooltip(
      message: label,
      triggerMode: TooltipTriggerMode.manual,
      child: Semantics(
        button: true,
        label: label,
        child: MenuSource(
          material: null,
          child: Builder(
            builder: (anchor) => MenuHoldGesture(
              onStart: (drag) => onMenu(anchor, drag),
              child: ElasticPress(
                onTap: () => onMenu(anchor),
                pressedScale: 1.12,
                builder: (context, press) => MenuSourceGlyph(
                  child: Container(
                    width: dim,
                    height: dim,
                    decoration: ShapeDecoration(
                      color: context.scheme.onSurface.withValues(alpha: 0.08 * press.clamp(0.0, 1.0)),
                      shape: const CircleBorder(),
                    ),
                    alignment: Alignment.center,
                    child: Icon(icon, size: compact ? 20 : 22, color: context.scheme.onSurface, semanticLabel: label),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Controls that turn into their menu
// ---------------------------------------------------------------------------

/// A control that shares its outline with the menu while they trade places.
class MenuSource extends StatefulWidget {
  const MenuSource({
    super.key,
    required this.child,
    this.onHidden,
    this.onVisibilityChanged,
    this.material = (variant: GlassVariant.clear, shadow: GlassShadow.button, tint: null),
  });

  final Widget child;
  /// Null for an icon that sits directly on its parent's surface.
  final GlassMaterial? material;

  /// Called when the control becomes fully hidden or starts to show again.
  final ValueChanged<bool>? onHidden;

  /// Lets a shared glass surface follow the visibility of this one action.
  final ValueChanged<double>? onVisibilityChanged;

  static MenuSourceState? maybeOf(BuildContext context) => context.findAncestorStateOfType<MenuSourceState>();

  @override
  State<MenuSource> createState() => MenuSourceState();
}

class MenuSourceState extends State<MenuSource> {
  final _glyph = GlobalKey(debugLabel: 'menu source glyph');
  final _origins = <MenuOrigin>{};
  double _visibility = 1;

  bool get hidden => _visibility == 0;

  /// The control's outline on screen.
  Rect? get globalRect {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
  }

  /// Captures the glyph after paint, before the handoff starts. [anchor]
  /// measures the control's visible outline (with any press transform), so
  /// the glyph can be placed in it.
  MenuOrigin begin({Rect? Function()? anchor}) {
    final origin = MenuOrigin._(this);
    _origins.add(origin);
    SchedulerBinding.instance.addPostFrameCallback((_) => _capture(origin, anchor));
    SchedulerBinding.instance.ensureVisualUpdate();
    return origin;
  }

  void _capture(MenuOrigin origin, Rect? Function()? anchor) {
    if (origin._ended) return;
    if (mounted) {
      final box = _glyph.currentContext?.findRenderObject();
      if (box is RenderRepaintBoundary && box.attached && box.hasSize && !box.size.isEmpty) {
        try {
          origin.anchorRect = anchor?.call() ?? globalRect;
          origin.glyphRect = MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
          origin.glyph = box.toImageSync(pixelRatio: MediaQuery.devicePixelRatioOf(context));
        } catch (_) {
          origin.glyph = null;
        }
      }
    }
    origin.ready.value = true;
    _updateVisibility();
  }

  void _updateVisibility() {
    if (!mounted) return;
    final value = _origins.fold(1.0, (v, origin) => math.min(v, 1 - origin.coverage));
    if (_visibility == value) return;
    final wasHidden = hidden;
    setState(() => _visibility = value);
    if (wasHidden != hidden) widget.onHidden?.call(hidden);
    widget.onVisibilityChanged?.call(value);
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: _visibility < 1,
    child: Opacity(opacity: _visibility, child: widget.child),
  );
}

/// The part of a [MenuSource] its menu carries away (the icon or label,
/// without the control's glass).
class MenuSourceGlyph extends StatelessWidget {
  const MenuSourceGlyph({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => RepaintBoundary(key: MenuSource.maybeOf(context)?._glyph, child: child);
}

/// A menu's hold on the control it grew out of.
class MenuOrigin {
  MenuOrigin._(this._source) : material = _source.widget.material;

  final MenuSourceState _source;
  final GlassMaterial? material;

  /// The control's glyph, captured just before it was hidden, where it was,
  /// and the control's outline at that moment.
  ui.Image? glyph;
  Rect? glyphRect, anchorRect;

  /// True once the glyph has been captured and the menu can start painting.
  final ready = ValueNotifier<bool>(false);
  bool _ended = false;
  Animation<double>? _clock;
  double? _closingFrom;
  double _coverageAtPop = 1;
  static const _departure = Interval(0, .14, curve: Curves.easeInOut);

  bool get ended => _ended;

  /// The share painted by the overlay. Both surfaces read the same clock.
  double get coverage => _overlayShare(MenuReturnMotion.revealButton);

  /// The carried ink stays legible while its glass dissolves into the button.
  double get glyphCoverage => _overlayShare(MenuReturnMotion.releaseGlyph);

  double _overlayShare(Curve release) {
    if (!ready.value || _ended) return 0;
    final clock = _clock;
    if (clock == null) return 1;
    final start = _closingFrom;
    if (start == null) return _departure.transform(clock.value);
    final u = MenuReturnMotion.progress(clock.value, start);
    return _coverageAtPop * (1 - release.transform(u));
  }

  void follow(Animation<double> route) {
    _detach();
    _closingFrom = null;
    _clock = route
      ..addStatusListener(_directionChanged)
      ..addListener(_source._updateVisibility);
    _source._updateVisibility();
  }

  void _directionChanged(AnimationStatus status) {
    if (status == AnimationStatus.reverse) {
      _coverageAtPop = coverage;
      _closingFrom = _clock!.value;
    } else if (status == AnimationStatus.forward) {
      _closingFrom = null;
    }
  }

  void _detach() {
    _clock
      ?..removeListener(_source._updateVisibility)
      ..removeStatusListener(_directionChanged);
    _clock = null;
  }

  /// The menu has gone: the control shows again in its place.
  void end() {
    if (_ended) return;
    _ended = true;
    _detach();
    _source._origins.remove(this);
    _source._updateVisibility();
    if (!ready.value) ready.value = true;
    final image = glyph;
    glyph = null;
    if (image != null) SchedulerBinding.instance.addPostFrameCallback((_) => image.dispose());
  }
}

/// One entry in a [GlassButtonGroup] or [GlassActionRow].
class GlassGroupItem {
  const GlassGroupItem({
    required this.icon,
    this.onPressed,
    this.onAnchoredPress,
    this.onMenu,
    this.tooltip,
    this.selected = false,
    this.activeIcon,
    this.badge,
  });

  final IconData icon;
  final IconData? activeIcon;
  final VoidCallback? onPressed;

  /// Like [onPressed], given the button's own context (to anchor a menu).
  final void Function(BuildContext anchor)? onAnchoredPress;
  final GlassMenuOpener? onMenu;
  final String? tooltip;
  final bool selected;
  final int? badge;

  bool get enabled => onPressed != null || onAnchoredPress != null || onMenu != null;

  void invoke(BuildContext anchor) {
    final anchored = onAnchoredPress;
    if (onMenu != null) {
      onMenu!(anchor);
    } else if (anchored != null) {
      anchored(anchor);
    } else {
      onPressed?.call();
    }
  }
}

/// Press state shared by fused glass bodies: which item is down, how far the
/// glass has swelled, where the finger tugs it and where it lights it.
mixin GooPressState<W extends StatefulWidget> on State<W>, SingleTickerProviderStateMixin<W> {
  late final LiquidMotion motion = LiquidMotion(vsync: this);
  late final SpringValue press = motion.spring(0, spec: LiquidSprings.press);
  late final SpringValue glow = motion.spring(0, spec: LiquidSprings.glowIn);
  late final SpringValue pullX = motion.spring(0, spec: LiquidSprings.follow, epsilon: 0.01);
  late final SpringValue pullY = motion.spring(0, spec: LiquidSprings.follow, epsilon: 0.01);
  static final _settle = SpringSpec.duration(420, bounce: 0.34);

  /// The pressed item, or -1.
  int active = -1;

  /// Where the finger (or a hovering mouse) is, in the body's coordinates.
  Offset? touch;
  Offset _originGlobal = Offset.zero;
  Offset _originLocal = Offset.zero;
  bool _tracking = false;
  Timer? _minimumPress;

  /// Furthest the glass can be tugged (rubber band limit).
  double pullLimit = 18;

  Offset get pull => Offset(pullX.value, pullY.value);
  bool get pressing => _tracking;

  void pressDown(int index, Offset local, Offset global) {
    if (_tracking) return;
    _minimumPress?.cancel();
    _minimumPress = Timer(const Duration(milliseconds: 80), () {
      _minimumPress = null;
      if (!_tracking) _settlePress();
    });
    active = index;
    touch = local;
    _originLocal = local;
    _originGlobal = global;
    _tracking = true;
    press.animateTo(1, LiquidSprings.press);
    glow.animateTo(1, LiquidSprings.glowIn);
    motion
      ..reduceMotion = Motion.reduced(context)
      ..kick();
  }

  void pressMove(Offset global) {
    if (!_tracking) return;
    final d = global - _originGlobal;
    touch = _originLocal + d;
    pullX.animateTo(rubberBand(d.dx, pullLimit), LiquidSprings.follow);
    pullY.animateTo(rubberBand(d.dy, pullLimit), LiquidSprings.follow);
    motion.kick();
  }

  void pressUp() {
    if (!_tracking) return;
    _tracking = false;
    if (_minimumPress == null) _settlePress();
  }

  void _settlePress() {
    press.animateTo(0, _settle);
    pullX.animateTo(0, LiquidSprings.jelly);
    pullY.animateTo(0, LiquidSprings.jelly);
    glow.animateTo(0, LiquidSprings.glowOut);
    motion.kick();
  }

  void hoverAt(Offset local) {
    if (_tracking) return;
    touch = local;
    glow.animateTo(0.3, LiquidSprings.hover);
    motion.kick();
  }

  void hoverExit() {
    if (_tracking) return;
    glow.animateTo(0, LiquidSprings.glowOut);
    motion.kick();
  }

  @override
  void dispose() {
    _minimumPress?.cancel();
    motion.dispose();
    super.dispose();
  }
}

/// One transform for the capsule, its icons, badges, semantics and hit targets.
class ConnectedPressTransform extends StatelessWidget {
  const ConnectedPressTransform({
    super.key,
    required this.capsule,
    required this.press,
    required this.pull,
    required this.touch,
    required this.child,
  });
  final Rect capsule;
  final double press;
  final Offset pull;
  final Offset? touch;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final center = capsule.center;
    final contact = (touch ?? center) - center;
    final shift = pull * 0.65 + Offset(contact.dx.clamp(-32.0, 32.0), contact.dy.clamp(-24.0, 24.0)) * (0.065 * press);
    final scale = 1 + .065 * press;
    return Transform(
      transform: Matrix4.identity()
        ..translateByDouble(center.dx + shift.dx, center.dy + shift.dy, 0, 1)
        ..scaleByDouble(scale, scale, 1, 1)
        ..translateByDouble(-center.dx, -center.dy, 0, 1),
      child: _GlassActionOrigin(rect: capsule, child: child),
    );
  }
}

/// The visual surface associated with an action, including the current press
/// transform. Menu placement and reverse animations use the same geometry.
class _GlassActionOrigin extends InheritedWidget {
  const _GlassActionOrigin({required this.rect, required super.child});
  final Rect rect;
  @override
  bool updateShouldNotify(_GlassActionOrigin old) => old.rect != rect;
}

Rect? Function()? glassActionAnchor(BuildContext context) {
  final source = context.getElementForInheritedWidgetOfExactType<_GlassActionOrigin>();
  final box = (source ?? context).findRenderObject();
  if (box is! RenderBox) return null;
  return () {
    if (!box.attached || !box.hasSize || (source != null && !source.mounted)) return null;
    final outline = source == null ? Offset.zero & box.size : (source.widget as _GlassActionOrigin).rect;
    final rect = MatrixUtils.transformRect(box.getTransformTo(null), outline);
    return rect.isFinite && !rect.isEmpty ? rect : null;
  };
}

/// Each action has its own callback and shares the motion of its glass body.
class GlassButtonGroup extends StatefulWidget {
  const GlassButtonGroup({super.key, required this.items, this.size});
  final List<GlassGroupItem> items;
  final double? size;

  @override
  State<GlassButtonGroup> createState() => _GlassButtonGroupState();
}

class _GlassButtonGroupState extends State<GlassButtonGroup> with SingleTickerProviderStateMixin, GooPressState {
  /// One hover platter for the whole capsule, gliding from button to button.
  late final GlidingHighlight _hover = GlidingHighlight(motion, epsilon: 0.001);

  void _hoverOver(Offset local, double s) {
    hoverAt(local);
    final i = (local.dx / s).floor().clamp(0, widget.items.length - 1);
    _hover.moveTo(i.toDouble(), i + 1.0, strength: widget.items[i].enabled ? 1 : 0);
  }

  @override
  Widget build(BuildContext context) {
    // The items share one capsule, so the whole capsule becomes the menu.
    final opensMenus = widget.items.any((i) => i.onMenu != null || i.onAnchoredPress != null);
    final group = _build(context, opensMenus);
    return opensMenus ? MenuSource(child: group) : group;
  }

  Widget _build(BuildContext context, bool opensMenus) {
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < widget.items.length; i++)
          GooItem(
            item: widget.items[i],
            size: widget.size ?? context.barButtonSize,
            swell: 0,
            hover: false,
            onDown: (local, global) => pressDown(i, local + Offset(i * (widget.size ?? context.barButtonSize), 0), global),
            onMove: (global) {
              if (active == i) pressMove(global);
            },
            onUp: () {
              if (active == i) pressUp();
            },
          ),
      ],
    );
    final s = widget.size ?? context.barButtonSize;
    final bounds = Rect.fromLTWH(0, 0, s * widget.items.length, s);
    pullLimit = s * .68;
    return MouseRegion(
      onHover: (e) => _hoverOver(e.localPosition, s),
      onExit: (_) {
        hoverExit();
        _hover.leave();
      },
      child: AnimatedBuilder(
        animation: motion,
        child: opensMenus ? MenuSourceGlyph(child: row) : row,
        builder: (context, child) {
          final amount = press.value.clamp(0.0, 1.4);
          return ConnectedPressTransform(
            capsule: bounds,
            press: amount,
            pull: pull,
            touch: touch,
            child: SizedBox.fromSize(
              size: bounds.size,
              child: GooGlass(
                shape: GooShape.single(bounds, s / 2),
                variant: GlassVariant.clear,
                shadow: GlassShadow.button,
                brightness: 1 + .1 * amount,
                glowAt: touch,
                glow: glow.value,
                grouped: true,
                child: Stack(clipBehavior: Clip.none, children: [?hoverPlatter(context, _hover, s), child!]),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The hover platter a run of [itemSize] buttons shares, where [glide] puts
/// it (in buttons); null while it is hidden.
Widget? hoverPlatter(BuildContext context, GlidingHighlight glide, double itemSize, {double opacity = 1}) {
  final a = glide.alpha.value.clamp(0.0, 1.0) * opacity;
  if (a <= 0.004) return null;
  final inset = 2 * (1 - a);
  final left = glide.start.value * itemSize + inset;
  final right = glide.end.value * itemSize - inset;
  return Positioned(
    key: const ValueKey('hover platter'),
    left: left,
    top: inset,
    width: math.max(0.0, right - left),
    height: itemSize - inset * 2,
    child: IgnorePointer(
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: context.scheme.onSurface.withValues(alpha: 0.08 * a),
          shape: const StadiumBorder(),
        ),
      ),
    ),
  );
}

/// A run of separate round glass buttons drawn as one body: at rest they are
/// distinct drops; the one under the finger swells, stretches towards a
/// dragging finger and melts into its neighbours through liquid necks, then
/// snaps apart with a wobble on release.
class GlassActionRow extends StatefulWidget {
  const GlassActionRow({super.key, required this.items, this.size, this.gap = 8, this.grouped = true})
    : assert(items.length <= GooShape.maxPills);

  final List<GlassGroupItem> items;
  final double? size;
  final double gap;
  final bool grouped;

  @override
  State<GlassActionRow> createState() => _GlassActionRowState();
}

class _GlassActionRowState extends State<GlassActionRow> with SingleTickerProviderStateMixin, GooPressState {
  /// A partly covered drop recedes inside the menu while its neighbours stay put.
  final _visibility = <int, double>{};

  @override
  void didUpdateWidget(covariant GlassActionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _visibility.removeWhere(
      (i, _) =>
          widget.gap == 0 ||
          i >= widget.items.length ||
          (widget.items[i].onMenu == null && widget.items[i].onAnchoredPress == null),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size ?? context.barButtonSize;
    final n = widget.items.length;
    final gap = widget.gap;
    if (gap == 0) return GlassButtonGroup(items: widget.items, size: s);
    final w = n * s + (n - 1) * gap;
    pullLimit = s * 0.78;
    return MouseRegion(
      onHover: (e) => hoverAt(e.localPosition),
      onExit: (_) => hoverExit(),
      child: AnimatedBuilder(
        animation: motion,
        builder: (context, _) {
          final p = press.value.clamp(0.0, 1.4);
          final tug = pull;
          // Necks grow with the press and with how far the drop is tugged.
          final neck = 17 * math.max(p.clamp(0.0, 1.0), (tug.distance / 12).clamp(0.0, 1.0)).toDouble();
          final pills = <GlassPill>[];
          final blends = <double>[];
          final items = <GlassPill>[];
          for (var i = 0; i < n; i++) {
            final g = i == active ? 4.0 * p : 0.0;
            var rect = Rect.fromLTWH(i * (s + gap), 0, s, s).inflate(g);
            if (i == active) rect = stretchRect(rect, tug);
            final pill = GlassPill(rect, rect.shortestSide / 2);
            items.add(pill);
            final visible = _visibility[i] ?? 1.0;
            if (visible == 0) continue;
            pills.add(
              visible == 1
                  ? pill
                  : GlassPill.capsule(
                      Rect.fromCenter(center: rect.center, width: rect.width * visible, height: rect.height * visible),
                    ),
            );
            final join = math.min(visible, _visibility[i - 1] ?? 1.0);
            blends.add(pills.length > 1 && (i == active || i - 1 == active) ? neck * join : 0);
          }
          if (pills.isEmpty) pills.add(GlassPill(Rect.fromCenter(center: items.first.rect.center, width: 0, height: 0), 0));
          return SizedBox(
            width: w,
            height: s,
            child: GooGlass(
              shape: GooShape(pills, blends: blends),
              variant: GlassVariant.clear,
              shadow: GlassShadow.button,
              brightness: 1 + 0.12 * p,
              glowAt: touch,
              glow: glow.value,
              grouped: widget.grouped,
              child: Row(
                children: [
                  for (var i = 0; i < n; i++) ...[
                    if (i > 0) SizedBox(width: gap),
                    _item(
                      i,
                      _GlassActionOrigin(
                        rect: items[i].rect.shift(Offset(-i * (s + gap), 0)),
                        child: GooItem(
                          item: widget.items[i],
                          size: s,
                          swell: i == active ? p : 0,
                          shift: i == active ? tug * 0.35 : Offset.zero,
                          onDown: (local, global) => pressDown(i, local + Offset(i * (s + gap), 0), global),
                          onMove: (global) {
                            if (active == i) pressMove(global);
                          },
                          onUp: () {
                            if (active == i) pressUp();
                          },
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _item(int i, Widget child) {
    final item = widget.items[i];
    if (item.onMenu == null && item.onAnchoredPress == null) return child;
    return MenuSource(
      key: ValueKey('menu source $i'),
      onVisibilityChanged: (value) => setState(() => _visibility[i] = value),
      child: MenuSourceGlyph(child: child),
    );
  }
}

/// One action inside a fused glass body (it draws no glass of its own).
class GooItem extends StatefulWidget {
  const GooItem({
    super.key,
    required this.item,
    required this.size,
    required this.swell,
    required this.onDown,
    required this.onMove,
    required this.onUp,
    this.shift = Offset.zero,
    this.opacity = 1,
    this.paintIcon = true,
    this.hover = true,
  });

  final GlassGroupItem item;
  final double size;
  final double swell;
  final Offset shift;
  final double opacity;
  final bool paintIcon;

  /// Draws its own hover platter; off in a capsule that draws one gliding
  /// platter for all its buttons.
  final bool hover;
  final void Function(Offset local, Offset global) onDown;
  final ValueChanged<Offset> onMove;
  final VoidCallback onUp;

  @override
  State<GooItem> createState() => _GooItemState();
}

class _GooItemState extends State<GooItem> {
  bool _hover = false;
  bool _focusHighlight = false;
  int? _pointer;
  @override
  void dispose() {
    _pointer = null;
    super.dispose();
  }

  void _activate() {
    if (!widget.item.enabled) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      final center = box.size.center(Offset.zero);
      widget.onDown(center, box.localToGlobal(center));
      widget.onUp();
    }
    widget.item.invoke(context);
  }

  void _release(PointerEvent event) {
    if (_pointer != event.pointer) return;
    _pointer = null;
    widget.onUp();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final item = widget.item;
    final enabled = item.enabled;
    final s = widget.size;
    final platter = item.selected
        ? scheme.primary.withValues(alpha: 0.16)
        : scheme.onSurface.withValues(alpha: ((widget.hover && _hover) || _focusHighlight) && enabled ? 0.08 : 0.0);
    // Hover, focus and selection fade in and out rather than switching.
    final fade = Motion.reduced(context) ? Duration.zero : const Duration(milliseconds: 160);
    Widget child = AnimatedContainer(
      duration: fade,
      curve: Curves.easeOutCubic,
      width: s,
      height: s,
      decoration: ShapeDecoration(
        color: platter,
        shape: CircleBorder(side: _focusHighlight ? BorderSide(color: scheme.primary, width: 1.5) : BorderSide.none),
      ),
      alignment: Alignment.center,
      child: !widget.paintIcon
          ? null
          : Transform.translate(
              offset: widget.shift,
              child: Transform.scale(
                scale: 1 + 0.14 * widget.swell,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: item.selected ? 1.0 : 0.0),
                  duration: fade,
                  curve: Curves.easeOutCubic,
                  builder: (context, on, _) => EmphasisIcon(
                    item.icon,
                    activeIcon: item.activeIcon ?? item.icon,
                    emphasis: on,
                    size: s * 0.46,
                    color: !enabled ? scheme.onSurface.withValues(alpha: 0.32) : Color.lerp(scheme.onSurface, scheme.primary, on)!,
                  ),
                ),
              ),
            ),
    );
    if ((item.badge ?? 0) > 0) {
      child = Stack(
        clipBehavior: Clip.none,
        children: [
          child,
          Positioned(top: -3, right: -3, child: CountBadge(count: item.badge!)),
        ],
      );
    }
    if (widget.opacity < 1) child = Opacity(opacity: widget.opacity.clamp(0.0, 1.0), child: child);
    child = Listener(
      onPointerDown: enabled
          ? (e) {
              if (_pointer != null || (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryMouseButton)) return;
              _pointer = e.pointer;
              lightHaptic();
              widget.onDown(e.localPosition, e.position);
            }
          : null,
      onPointerMove: (e) {
        if (_pointer == e.pointer) widget.onMove(e.position);
      },
      onPointerUp: _release,
      onPointerCancel: _release,
      child: RawGestureDetector(
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        gestures: {TapGestureRecognizer: liquidTapRecognizer(this, onTap: enabled ? () => item.invoke(context) : null)},
        child: child,
      ),
    );
    child = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: child,
    );
    if (item.onMenu != null) {
      child = MenuHoldGesture(onStart: (drag) => item.onMenu!(context, drag), child: child);
    }
    if (item.tooltip != null) {
      child = Tooltip(message: item.tooltip!, triggerMode: item.onMenu == null ? null : TooltipTriggerMode.manual, child: child);
    }
    return Semantics(
      button: true,
      label: item.tooltip,
      selected: item.selected,
      enabled: enabled,
      onTap: enabled ? _activate : null,
      child: FocusableActionDetector(
        enabled: enabled,
        onShowFocusHighlight: (value) => setState(() => _focusHighlight = value),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _activate();
              return null;
            },
          ),
        },
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        child: child,
      ),
    );
  }
}

/// A glass button group that grows into a search field.
///
/// The same capsule stretches sideways; its search icon glides to the field's start, the other actions
/// dissolve, and [leading] (the title the field replaces) shrinks away.
/// Reversing the spring returns the outline to the original action group.
/// Closed, it behaves exactly like a [GlassButtonGroup] of [items].
class GlassSearchMorph extends StatefulWidget {
  const GlassSearchMorph({
    super.key,
    required this.open,
    required this.items,
    required this.field,
    this.leading,
    this.leadingAlignment = Alignment.center,
    this.size,
    this.maxFieldWidth = 560,
    this.expandedSlotWidth,
  });

  final bool open;

  /// The group's actions. The first is the search action: its icon becomes
  /// the field's icon. With no actions, [leading] fills the collapsed capsule.
  final List<GlassGroupItem> items;

  /// The field's content (text field and its controls), laid out after the
  /// icon. Kept alive while open.
  final Widget field;

  /// What the field replaces when open (e.g. the document title).
  final Widget? leading;
  final AlignmentGeometry leadingAlignment;
  final double? size;
  final double maxFieldWidth;

  /// Final width available after the surrounding toolbar buttons retract.
  final double? expandedSlotWidth;

  @override
  State<GlassSearchMorph> createState() => _GlassSearchMorphState();
}

class _GlassSearchMorphState extends State<GlassSearchMorph> with SingleTickerProviderStateMixin, GooPressState {
  static final _openSpring = SpringSpec.duration(560, bounce: 0.18);
  static final _closeSpring = SpringSpec.duration(440, bounce: 0.08);

  late final SpringValue _t = motion.spring(widget.open ? 1 : 0, spec: _openSpring, epsilon: 0.0005);

  /// Closed, one hover platter glides along the actions, as in a button group.
  late final GlidingHighlight _hover = GlidingHighlight(motion, epsilon: 0.001);

  @override
  void didUpdateWidget(covariant GlassSearchMorph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.open != widget.open) {
      final target = widget.open ? 1.0 : 0.0;
      _t.animateTo(target, widget.open ? _openSpring : _closeSpring);
      motion
        ..reduceMotion = Motion.reduced(context)
        ..kick();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size ?? context.barButtonSize;
    pullLimit = s * 0.68;
    return LayoutBuilder(
      builder: (context, constraints) =>
          AnimatedBuilder(animation: motion, builder: (context, _) => _morph(context, constraints.maxWidth, s)),
    );
  }

  Widget _morph(BuildContext context, double w, double s) {
    final scheme = context.scheme;
    final glass = GlassTheme.of(context);
    final n = widget.items.length;
    final titleOnly = n == 0;
    final gw = titleOnly ? w : s * n;
    final e1 = _t.value.clamp(0.0, 1.0);
    final openW = math.max(gw, math.min(w, widget.maxFieldWidth));
    final fieldLeft = w - (gw + (openW - gw) * e1);
    final field = Rect.fromLTRB(fieldLeft, 0, w, s);
    final layoutWidth = math.max(gw, math.min(widget.expandedSlotWidth ?? w, widget.maxFieldWidth));
    final contentWidth = math.max(0.0, layoutWidth - s * 1.02);
    final p = press.value.clamp(0.0, 1.4);

    final pressShare = (1 - e1 * 3).clamp(0.0, 1.0);
    // The icon glides ahead of the content, which fades in behind it.
    final iconLeft = (w - gw) + (fieldLeft + s * 0.1 - (w - gw)) * Curves.easeOutCubic.transform(e1);
    // The content trails the gliding icon, so they never overlap.
    final contentLeft = math.max(fieldLeft + s * 1.02, iconLeft + s * 0.92);
    final titleOpacity = (1 - e1 / .45).clamp(0.0, 1.0);
    final title = Opacity(
      opacity: titleOpacity,
      child: Transform.scale(scale: titleOnly ? 1 : 1 - .08 * e1, child: widget.leading),
    );
    return SizedBox(
      width: w,
      height: s,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (widget.leading != null && e1 < .995)
            Positioned(
              key: const ValueKey('leading'),
              left: 0,
              top: 0,
              bottom: 0,
              right: titleOnly ? 0 : gw + 10,
              child: IgnorePointer(
                ignoring: e1 > 0.15,
                child: titleOnly ? title : Align(alignment: widget.leadingAlignment, child: title),
              ),
            ),
          Positioned.fill(
            child: ConnectedPressTransform(
              capsule: field,
              press: p * pressShare,
              pull: pull * pressShare,
              touch: touch,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    key: const ValueKey('glass'),
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: titleOnly ? 1 - titleOpacity : 1,
                        child: GooGlass(
                          shape: GooShape.single(field, s / 2),
                          captureBounds: widget.open || e1 > 0.001 ? Rect.fromLTRB(w - openW, 0, w, s) : null,
                          variant: GlassVariant.clear,
                          tintOpacity:
                              glass.tintOpacity *
                              (GlassVariant.clear.tint + (GlassVariant.regular.tint - GlassVariant.clear.tint) * e1),
                          lensStrength: 1 - 0.13 * e1,
                          shadow: GlassShadow.button,
                          brightness: 1 + 0.10 * p,
                          glowAt: touch,
                          glow: glow.value,
                          grouped: true,
                        ),
                      ),
                    ),
                  ),
                  // The group's actions while closed.
                  if (!titleOnly && e1 < 0.6)
                    Positioned(
                      key: const ValueKey('items'),
                      left: w - gw,
                      top: 0,
                      width: gw,
                      height: s,
                      child: IgnorePointer(
                        ignoring: e1 > 0.05 || widget.open,
                        child: MouseRegion(
                          onHover: (ev) {
                            hoverAt(ev.localPosition + Offset(w - gw, 0));
                            final i = (ev.localPosition.dx / s).floor().clamp(0, n - 1);
                            _hover.moveTo(i.toDouble(), i + 1.0, strength: widget.items[i].enabled ? 1 : 0);
                          },
                          onExit: (_) {
                            hoverExit();
                            _hover.leave();
                          },
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              ?hoverPlatter(context, _hover, s, opacity: (1 - e1 * 3).clamp(0.0, 1.0)),
                              Row(
                                children: [
                                  for (var i = 0; i < n; i++)
                                    GooItem(
                                      item: widget.items[i],
                                      size: s,
                                      swell: 0,
                                      hover: false,
                                      opacity: (1 - e1 * 3).clamp(0.0, 1.0),
                                      paintIcon: i != 0,
                                      onDown: (local, global) => pressDown(i, local + Offset(w - gw + i * s, 0), global),
                                      onMove: (global) {
                                        if (active == i) pressMove(global);
                                      },
                                      onUp: () {
                                        if (active == i) pressUp();
                                      },
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  // The search icon glides from its slot to the start of the field.
                  Positioned(
                    key: const ValueKey('icon'),
                    left: iconLeft,
                    top: 0,
                    width: s,
                    height: s,
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: titleOnly ? e1 : 1,
                        child: Center(
                          child: Icon(
                            widget.items.firstOrNull?.icon ?? Icons.search_rounded,
                            size: s * 0.46 - (s * 0.46 - 19) * e1,
                            color: Color.lerp(scheme.onSurface, scheme.primary, e1),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (widget.open || e1 > 0.01)
                    Positioned(
                      key: const ValueKey('field'),
                      left: contentLeft,
                      right: 0,
                      top: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        ignoring: !widget.open || e1 < 0.6,
                        child: Opacity(
                          opacity: ((e1 - 0.55) / 0.45).clamp(0.0, 1.0),
                          child: ClipRect(
                            child: OverflowBox(
                              alignment: Alignment.centerLeft,
                              minWidth: contentWidth,
                              maxWidth: contentWidth,
                              child: widget.field,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum PillStyle { filled, tonal, plain, destructive }

/// Capsule button with the iOS tint press (dims in light, brightens in dark).
class PillButton extends StatefulWidget {
  const PillButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.style = PillStyle.filled,
    this.expand = false,
    this.height,
    this.compact = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final PillStyle style;
  final bool expand;
  final double? height;
  final bool compact;

  @override
  State<PillButton> createState() => _PillButtonState();
}

class _PillButtonState extends State<PillButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final colors = context.colors;
    final enabled = widget.onPressed != null;
    final (bg, fg) = switch (widget.style) {
      PillStyle.filled => (scheme.primary, scheme.onPrimary),
      PillStyle.tonal => (colors.level(context.raisedSurfaceLevel), scheme.onSurface),
      PillStyle.plain => (Colors.transparent, scheme.primary),
      PillStyle.destructive => (colors.destructive, Colors.white),
    };
    final h = widget.height ?? (widget.compact ? 34.0 : (context.isDesktop ? 38.0 : 46.0));
    final pressedOverlay = colors.isDark ? Colors.white.withValues(alpha: 0.20) : Colors.black.withValues(alpha: 0.06);
    final row = Row(
      mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.icon != null) ...[Icon(widget.icon, size: h * 0.42, color: fg), SizedBox(width: h * 0.16)],
        Flexible(
          child: Text(
            widget.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.text.labelLarge?.copyWith(color: fg, fontSize: widget.compact ? 13.5 : null),
          ),
        ),
      ],
    );
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: ElasticPress(
          onTap: widget.onPressed,
          enabled: enabled,
          pressedScale: 1.05,
          builder: (context, press) {
            final p = press.clamp(0.0, 1.0);
            // The hover tint fades in and out instead of switching.
            return TweenAnimationBuilder<double>(
              tween: Tween(end: _hover && enabled ? 1.0 : 0.0),
              duration: Motion.reduced(context) ? Duration.zero : const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              child: row,
              builder: (context, hover, row) {
                final tint = Color.lerp(scheme.onSurface.withValues(alpha: 0.04 * hover), pressedOverlay, p)!;
                return Opacity(
                  opacity: !enabled ? 0.4 : (colors.isDark ? 1.0 : 1.0 - 0.16 * p),
                  child: Container(
                    height: h,
                    padding: EdgeInsets.symmetric(horizontal: widget.compact ? 14 : 20),
                    decoration: ShapeDecoration(color: Color.alphaBlend(tint, bg), shape: const StadiumBorder()),
                    child: row,
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// Liquid switch. At rest a white thumb on a tinted track; under the finger
/// the thumb swells into a clear glass lens that bulges past the track's
/// ends, stretches as it travels and wobbles when it lands.
class AppSwitch extends StatefulWidget {
  const AppSwitch({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  State<AppSwitch> createState() => _AppSwitchState();
}

class _AppSwitchState extends State<AppSwitch> with SingleTickerProviderStateMixin {
  late final LiquidMotion _m = LiquidMotion(vsync: this, beforeStep: _couple);
  late final SpringValue _pos = _m.spring(widget.value ? 1 : 0, spec: LiquidSprings.toggle, epsilon: 0.0005);
  late final SpringValue _lift = _m.spring(0, spec: LiquidSprings.press);
  late final SpringValue _jelly = _m.spring(0, spec: LiquidSprings.jelly);
  late final SpringValue _glow = _m.spring(0, spec: LiquidSprings.glowIn);
  Timer? _drop;
  bool _dragging = false;
  bool _tapHandled = false;
  int? _pointer;
  double _downX = 0;
  double _dragFrom = 0;
  double _dragDx = 0;
  Offset? _touch;
  double _travel = 20;
  double _thumb = 24;
  ScrollPosition? _scrollPosition;
  double _scrollStart = 0;

  bool get _enabled => widget.onChanged != null;

  void _attachScroll() {
    _detachScroll();
    final pos = Scrollable.maybeOf(context)?.position;
    if (pos == null) return;
    _scrollPosition = pos;
    _scrollStart = pos.pixels;
    pos.addListener(_onScrollChanged);
  }

  void _detachScroll() {
    _scrollPosition?.removeListener(_onScrollChanged);
    _scrollPosition = null;
  }

  void _onScrollChanged() {
    final pos = _scrollPosition;
    if (_pointer == null || _dragging || pos == null) return;
    if ((pos.pixels - _scrollStart).abs() > 8.0) {
      _pointer = null;
      _detachScroll();
      _release();
    }
  }

  /// The lens stretches with its speed (thumb widths per second).
  void _couple(double dt) {
    final speed = (_pos.velocity * _travel).abs() / _thumb;
    _jelly.animateTo((speed / 3).clamp(0.0, 1.0));
  }

  @override
  void didUpdateWidget(covariant AppSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value && !_dragging) {
      _pos.animateTo(widget.value ? 1 : 0, LiquidSprings.toggle);
      _m.kick();
    }
  }

  @override
  void dispose() {
    _detachScroll();
    _drop?.cancel();
    _m.dispose();
    super.dispose();
  }

  void _press(Offset at) {
    _drop?.cancel();
    _touch = at;
    _lift.animateTo(1, LiquidSprings.press);
    _glow.animateTo(1, LiquidSprings.glowIn);
    _m.kick();
  }

  void _release({Duration delay = Duration.zero}) {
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

  void _set(bool on, {SpringSpec? spring}) {
    _pos.animateTo(on ? 1 : 0, spring ?? LiquidSprings.toggle);
    _m.kick();
    if (on != widget.value) {
      lightHaptic();
      widget.onChanged?.call(on);
    }
  }

  @override
  Widget build(BuildContext context) {
    _m.reduceMotion = Motion.reduced(context);
    final u = context.isDesktop ? 0.84 : 1.0;
    final w = 52 * u, h = 32 * u, inset = 4 * u;
    _thumb = 24 * u;
    _travel = w - inset * 2 - _thumb;
    final enabled = _enabled;
    return Semantics(
      toggled: widget.value,
      enabled: enabled,
      onTap: enabled ? () => _set(!widget.value) : null,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: Listener(
          onPointerDown: enabled
              ? (e) {
                  if (_pointer != null || (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryMouseButton)) {
                    return;
                  }
                  _pointer = e.pointer;
                  _downX = e.localPosition.dx;
                  _tapHandled = false;
                  _attachScroll();
                  _press(e.localPosition);
                }
              : null,
          onPointerUp: (e) {
            if (_pointer != e.pointer) return;
            _pointer = null;
            _detachScroll();
            scheduleMicrotask(() {
              if (!mounted || _pointer != null || _dragging || _tapHandled) return;
              _release();
            });
          },
          onPointerCancel: (e) {
            if (_pointer != e.pointer) return;
            _pointer = null;
            _detachScroll();
            if (!_dragging) _release();
          },
          child: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: {
              if (enabled) ...{
                TapGestureRecognizer: liquidTapRecognizer(
                  this,
                  onTap: () {
                    _tapHandled = true;
                    _set(!widget.value);
                    // Keep the lens up a moment so the travel reads as liquid.
                    _release(delay: const Duration(milliseconds: 200));
                  },
                ),
                HorizontalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
                  () => HorizontalDragGestureRecognizer(debugOwner: this),
                  (r) => r
                    ..onStart = (e) {
                      _dragging = true;
                      _dragFrom = _pos.value;
                      _dragDx = e.localPosition.dx - _downX;
                      _press(e.localPosition);
                      final raw = _dragFrom + _dragDx / _travel;
                      final inside = raw.clamp(0.0, 1.0);
                      _pos.animateTo(inside + rubberBand(raw - inside, 0.24), LiquidSprings.follow);
                      _m.kick();
                    }
                    ..onUpdate = (e) {
                      _dragDx += e.delta.dx;
                      _touch = e.localPosition;
                      final raw = _dragFrom + _dragDx / _travel;
                      final inside = raw.clamp(0.0, 1.0);
                      _pos.animateTo(inside + rubberBand(raw - inside, 0.24), LiquidSprings.follow);
                      _m.kick();
                    }
                    ..onEnd = (e) {
                      _dragging = false;
                      final v = e.primaryVelocity ?? 0;
                      _set(v.abs() > 300 ? v > 0 : _pos.value > 0.5, spring: LiquidSprings.settle);
                      _release();
                    }
                    ..onCancel = () {
                      _dragging = false;
                      _set(widget.value, spring: LiquidSprings.settle);
                      _release();
                    },
                ),
              },
            },
            child: AnimatedBuilder(animation: _m, builder: (context, _) => _buildSwitch(context, w, h, inset, u, enabled)),
          ),
        ),
      ),
    );
  }

  Widget _buildSwitch(BuildContext context, double w, double h, double inset, double u, bool enabled) {
    final scheme = context.scheme;
    final colors = context.colors;
    final pos = _pos.value;
    final lift = _lift.value.clamp(0.0, 1.25);
    final up = lift.clamp(0.0, 1.0);
    final d = _thumb;
    // Mid-travel the resting thumb stretches (34×22 at the middle).
    final travel = math.sin(math.pi * pos.clamp(0.0, 1.0)) * (1 - up);
    final j = _jelly.value.clamp(-0.6, 1.0);
    final restW = d + 10 * u * travel, restH = d - 2 * u * travel;
    final heldW = 40 * u + 10 * u * j, heldH = 30 * u - 2 * u * j;
    final tw = restW + (heldW - restW) * lift;
    final th = restH + (heldH - restH) * lift;
    final cx = inset + d / 2 + pos * _travel;
    final thumb = Rect.fromCenter(center: Offset(cx, h / 2), width: tw, height: th);
    final track = Color.lerp(colors.inset, scheme.primary, pos.clamp(0.0, 1.0))!;
    final touch = _touch;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: SizedBox(
        width: w,
        height: h,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: ShapeDecoration(color: track, shape: const StadiumBorder()),
              ),
            ),
            if (up < 0.999)
              Positioned.fromRect(
                rect: thumb,
                child: Opacity(
                  opacity: 1 - up,
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: Colors.white,
                      shape: const StadiumBorder(),
                      shadows: [
                        BoxShadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 6, offset: const Offset(0, 2)),
                        BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 1, offset: const Offset(0, 0.5)),
                      ],
                    ),
                  ),
                ),
              ),
            if (up > 0.01)
              Positioned.fromRect(
                rect: thumb,
                child: IgnorePointer(
                  child: LiquidGlass(
                    borderRadius: thumb.shortestSide / 2,
                    variant: GlassVariant.selectionLens,
                    tint: Colors.white,
                    tintOpacity: (colors.isDark ? 0.06 : 0.12) * up,
                    shadow: GlassShadow.lens,
                    shadowOpacity: 0.7 * up,
                    lensStrength: 1.5,
                    magnify: 0.06 * up,
                    lensBrightness: colors.isDark ? 1 + 0.33 * up : 1 + 0.05 * up,
                    glowAt: touch == null ? null : touch - thumb.topLeft,
                    glow: _glow.value,
                    grouped: false,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A label whose weight follows a gliding selection. The interface font has
/// only a regular and a bold face, so switching the weight halfway would pop:
/// while [emphasis] is between 0 and 1 the two faces cross-fade instead.
class EmphasisText extends StatelessWidget {
  const EmphasisText(
    this.text, {
    super.key,
    required this.style,
    required this.emphasis,
    this.regular = FontWeight.w500,
    this.strong = FontWeight.w700,
    this.textScaler,
  });

  final String text;
  final TextStyle style;
  final double emphasis;
  final FontWeight regular, strong;
  final TextScaler? textScaler;

  @override
  Widget build(BuildContext context) {
    final e = emphasis.clamp(0.0, 1.0);
    final color = style.color ?? DefaultTextStyle.of(context).style.color ?? const Color(0xFF000000);
    Text face(FontWeight weight, double share) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textScaler: textScaler,
      style: style.copyWith(
        fontWeight: weight,
        color: color.withValues(alpha: color.a * share),
      ),
    );
    if (e <= 0) return face(regular, 1);
    if (e >= 1) return face(strong, 1);
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: Stack(alignment: Alignment.center, children: [face(regular, 1 - e), face(strong, e)]),
    );
  }
}

/// An icon whose outlined and filled forms cross-fade with [emphasis]
/// rather than swapping halfway through a glide.
class EmphasisIcon extends StatelessWidget {
  const EmphasisIcon(this.icon, {super.key, required this.activeIcon, required this.emphasis, required this.size, required this.color});

  final IconData icon, activeIcon;
  final double emphasis, size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final e = emphasis.clamp(0.0, 1.0);
    if (icon == activeIcon || e <= 0) return Icon(e >= .5 ? activeIcon : icon, size: size, color: color);
    if (e >= 1) return Icon(activeIcon, size: size, color: color);
    return Stack(
      alignment: Alignment.center,
      children: [
        Icon(
          icon,
          size: size,
          color: color.withValues(alpha: color.a * (1 - e)),
        ),
        Icon(
          activeIcon,
          size: size,
          color: color.withValues(alpha: color.a * e),
        ),
      ],
    );
  }
}

class Segment<T> {
  const Segment(this.value, this.label, {this.icon, this.tooltip});

  final T value;
  final String label;
  final IconData? icon;
  final String? tooltip;
}

/// Connected segmented control (tabs). The chosen segment is a solid accent
/// droplet that glides between options and stretches with its speed. Press
/// it and it lifts into a clear glass lens you can drag; let go and it
/// drops onto the nearest option with a wobble.
class SegmentedControl<T> extends StatefulWidget {
  const SegmentedControl({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.height,
    this.iconsOnly = false,
    this.stacked = false,
  });

  final List<Segment<T>> segments;
  final T selected;
  final ValueChanged<T> onChanged;
  final double? height;
  final bool iconsOnly;

  /// Icon above label (mobile dashboard tiles).
  final bool stacked;

  @override
  State<SegmentedControl<T>> createState() => _SegmentedControlState<T>();
}

class _SegmentedControlState<T> extends State<SegmentedControl<T>> with SingleTickerProviderStateMixin {
  static const _pad = 3.0;

  late final LiquidMotion _m = LiquidMotion(vsync: this, beforeStep: _couple);
  late final SpringValue _x = _m.spring(_index.toDouble(), spec: LiquidSprings.travel, epsilon: 0.0005);
  late final SpringValue _lift = _m.spring(0, spec: LiquidSprings.press);
  late final SpringValue _jelly = _m.spring(0, spec: LiquidSprings.jelly);
  late final SpringValue _glow = _m.spring(0, spec: LiquidSprings.glowIn);

  /// The hover platter, in segments: it glides from segment to segment.
  late final GlidingHighlight _hover = GlidingHighlight(_m, epsilon: 0.001);
  bool _dragging = false;
  int? _pointer;
  double _dragX = 0;
  Offset? _touch;
  int? _hoverIndex;
  int? _pressed;
  double _segW = 1;
  ScrollPosition? _scrollPosition;
  double _scrollStart = 0;

  int get _index => math.max(0, widget.segments.indexWhere((s) => s.value == widget.selected));
  int get _last => widget.segments.length - 1;

  void _attachScroll() {
    _detachScroll();
    final pos = Scrollable.maybeOf(context)?.position;
    if (pos == null) return;
    _scrollPosition = pos;
    _scrollStart = pos.pixels;
    pos.addListener(_onScrollChanged);
  }

  void _detachScroll() {
    _scrollPosition?.removeListener(_onScrollChanged);
    _scrollPosition = null;
  }

  void _onScrollChanged() {
    final pos = _scrollPosition;
    if (_pointer == null || _dragging || pos == null) return;
    if ((pos.pixels - _scrollStart).abs() > 8.0) {
      _pointer = null;
      _pressed = null;
      _detachScroll();
      _lens(false);
    }
  }

  /// Stretch follows speed (segments per second).
  void _couple(double dt) {
    _jelly.animateTo((_x.velocity.abs() / 3).clamp(0.0, 1.0));
  }

  @override
  void didUpdateWidget(covariant SegmentedControl<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && (_x.target - _index).abs() > 0.001) {
      _x.animateTo(_index.toDouble(), LiquidSprings.travel);
      _m.kick();
    }
    if (_hoverIndex != null) _hoverOver(_hoverIndex);
  }

  /// Glides the hover platter to segment [i] (null: the pointer left). It
  /// fades over the chosen segment, which the thumb marks, and while the
  /// thumb is dragged.
  void _hoverOver(int? i) {
    _hoverIndex = i;
    if (i == null) {
      _hover.leave();
    } else {
      _hover.moveTo(i.toDouble(), i + 1.0, strength: i == _index || _dragging ? 0 : 1);
    }
  }

  @override
  void dispose() {
    _detachScroll();
    _m.dispose();
    super.dispose();
  }

  int _indexAt(double dx) => ((dx - _pad) / _segW).floor().clamp(0, _last);

  void _lens(bool up) {
    _lift.animateTo(up ? 1 : 0, up ? LiquidSprings.press : LiquidSprings.lift);
    _glow.animateTo(up ? 1 : 0, up ? LiquidSprings.glowIn : LiquidSprings.glowOut);
    _m.kick();
  }

  void _select(int i, SpringSpec spring) {
    _x.animateTo(i.toDouble(), spring);
    _m.kick();
    if (i != _index) {
      lightHaptic();
      widget.onChanged(widget.segments[i].value);
    }
  }

  void _onPointerDown(PointerDownEvent e) {
    if (_pointer != null || (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryMouseButton)) return;
    _pointer = e.pointer;
    _touch = e.localPosition;
    _pressed = _indexAt(e.localPosition.dx);
    _attachScroll();
    // Pressing the chosen segment lifts it into a lens.
    if (_pressed == _index) {
      _lens(true);
    } else {
      _m.kick();
    }
  }

  void _onPointerUpOrCancel(PointerEvent e) {
    if (_pointer != e.pointer) return;
    _pointer = null;
    _pressed = null;
    _detachScroll();
    if (!_dragging) _lens(false);
  }

  void _onTapUp(TapUpDetails e) {
    _pressed = null;
    _select(_indexAt(e.localPosition.dx), LiquidSprings.travel);
    _lens(false);
  }

  void _onDragStart(DragStartDetails e) {
    _dragging = true;
    _pressed = null;
    _touch = e.localPosition;
    _dragX = (e.localPosition.dx - _pad - _segW / 2) / _segW;
    if (_hoverIndex != null) _hoverOver(_hoverIndex);
    _lens(true);
    _follow();
  }

  void _onDragUpdate(DragUpdateDetails e) {
    _dragX += e.delta.dx / _segW;
    _touch = e.localPosition;
    _follow();
  }

  void _follow() {
    final inside = _dragX.clamp(0.0, _last.toDouble());
    _x.animateTo(inside + rubberBand(_dragX - inside, 0.36), LiquidSprings.follow);
    _m.kick();
  }

  void _onDragEnd(DragEndDetails e) {
    _dragging = false;
    // Project the fling 100 ms ahead and drop onto the nearest option.
    final v = (e.primaryVelocity ?? 0) / _segW;
    _select((_x.value + v * 0.1).round().clamp(0, _last), LiquidSprings.settle);
    _lens(false);
    if (_hoverIndex != null) _hoverOver(_hoverIndex);
  }

  void _onDragCancel() {
    _dragging = false;
    _x.animateTo(_index.toDouble(), LiquidSprings.settle);
    _lens(false);
    if (_hoverIndex != null) _hoverOver(_hoverIndex);
  }

  @override
  Widget build(BuildContext context) {
    _m.reduceMotion = Motion.reduced(context);
    final n = widget.segments.length;
    final h = widget.height ?? (widget.stacked ? 58.0 : (context.isDesktop ? 34.0 : 40.0));
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth.isFinite ? constraints.maxWidth : n * (widget.iconsOnly ? 48.0 : 96.0);
        _segW = (maxW - _pad * 2) / n;
        return MouseRegion(
          onHover: (e) {
            final i = _indexAt(e.localPosition.dx);
            if (i != _hoverIndex) _hoverOver(i);
          },
          onExit: (_) => _hoverOver(null),
          child: Listener(
            onPointerDown: _onPointerDown,
            onPointerUp: _onPointerUpOrCancel,
            onPointerCancel: _onPointerUpOrCancel,
            child: RawGestureDetector(
              behavior: HitTestBehavior.opaque,
              gestures: {
                TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                  () => TapGestureRecognizer(
                    debugOwner: this,
                    preAcceptSlopTolerance: kLiquidTapSlop,
                    postAcceptSlopTolerance: kLiquidTapSlop,
                  ),
                  (r) => r.onTapUp = _onTapUp,
                ),
                HorizontalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
                  () => HorizontalDragGestureRecognizer(debugOwner: this),
                  (r) => r
                    ..onStart = _onDragStart
                    ..onUpdate = _onDragUpdate
                    ..onEnd = _onDragEnd
                    ..onCancel = _onDragCancel,
                ),
              },
              child: AnimatedBuilder(animation: _m, builder: (context, _) => _buildTrack(context, maxW, h)),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTrack(BuildContext context, double width, double h) {
    final scheme = context.scheme;
    final colors = context.colors;
    final n = widget.segments.length;
    final segW = _segW;
    final x = _x.value;
    final lift = _lift.value.clamp(0.0, 1.25);
    final up = lift.clamp(0.0, 1.0);
    final j = _jelly.value.clamp(-0.8, 1.0);
    final grow = 3.0 * lift;
    final baseH = h - _pad * 2;
    final tw = (segW + grow * 2) * (1 + 0.18 * j);
    final th = (baseH + grow * 2) * (1 - 0.12 * j);
    final thumb = Rect.fromCenter(center: Offset(_pad + x * segW + segW / 2, h / 2), width: tw, height: th);
    final radius = math.min((widget.stacked ? 15.0 : baseH / 2) + grow, thumb.shortestSide / 2);
    final touch = _touch;
    return SizedBox(
      width: width,
      height: h,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: colors.level(context.raisedSurfaceLevel),
                shape: RoundedSuperellipseBorder(borderRadius: Corners.all(widget.stacked ? 18 : h / 2)),
              ),
            ),
          ),
          if (_hover.alpha.value > 0.004)
            Positioned(
              key: const ValueKey('hover platter'),
              left: _pad + _hover.start.value * segW,
              top: _pad,
              width: math.max(0.0, (_hover.end.value - _hover.start.value) * segW),
              height: baseH,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: scheme.onSurface.withValues(alpha: 0.05 * _hover.alpha.value.clamp(0.0, 1.0)),
                  shape: RoundedSuperellipseBorder(borderRadius: Corners.all(widget.stacked ? 15 : baseH / 2)),
                ),
              ),
            ),
          if (up < 0.999)
            Positioned.fromRect(
              rect: thumb,
              child: Opacity(
                opacity: 1 - up,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: scheme.primary,
                    shape: RoundedSuperellipseBorder(borderRadius: Corners.all(radius)),
                  ),
                ),
              ),
            ),
          if (up > 0.01)
            Positioned.fromRect(
              rect: thumb,
              child: IgnorePointer(
                child: LiquidGlass(
                  borderRadius: radius,
                  variant: GlassVariant.selectionLens,
                  tint: scheme.primary,
                  tintOpacity: 0.10 * up,
                  shadow: GlassShadow.lens,
                  shadowOpacity: 0.55 * up,
                  lensStrength: 1.4,
                  magnify: 0.08 * up,
                  lensBrightness: colors.isDark ? 1 + 0.25 * up : 1.0,
                  glowAt: touch == null ? null : touch - thumb.topLeft,
                  glow: _glow.value,
                  grouped: false,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          Row(
            children: [
              const SizedBox(width: _pad),
              for (var i = 0; i < n; i++)
                SizedBox(
                  width: segW,
                  height: h,
                  child: _SegmentCell<T>(
                    segment: widget.segments[i],
                    selected: widget.segments[i].value == widget.selected,
                    emphasis: (1 - (x - i).abs()).clamp(0.0, 1.0),
                    lift: up,
                    pressed: _pressed == i && i != _index,
                    iconsOnly: widget.iconsOnly,
                    stacked: widget.stacked,
                    onTap: () => _select(i, LiquidSprings.travel),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SegmentCell<T> extends StatelessWidget {
  const _SegmentCell({
    required this.segment,
    required this.selected,
    required this.emphasis,
    required this.lift,
    required this.pressed,
    required this.iconsOnly,
    required this.stacked,
    required this.onTap,
  });

  final Segment<T> segment;
  final bool selected;

  /// How much of the thumb sits on this segment.
  final double emphasis;

  /// How far the thumb has lifted into a clear lens.
  final double lift;
  final bool pressed;
  final bool iconsOnly;
  final bool stacked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    // Under a solid thumb the label inverts; under the clear lens it does not.
    final color = Color.lerp(scheme.onSurface, scheme.onPrimary, emphasis * (1 - lift))!;
    final style = (context.text.labelLarge ?? const TextStyle()).copyWith(color: color, fontSize: stacked ? 12.5 : null);
    // Bold under the thumb, regular beside it, cross-fading as it passes.
    final label = EmphasisText(segment.label, style: style, emphasis: emphasis);
    Widget child;
    if (stacked) {
      child = Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (segment.icon != null) Icon(segment.icon, size: 20, color: color),
          const SizedBox(height: 3),
          label,
        ],
      );
    } else if (iconsOnly && segment.icon != null) {
      child = Icon(segment.icon, size: 19, color: color);
    } else {
      child = Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (segment.icon != null) ...[Icon(segment.icon, size: 17, color: color), const SizedBox(width: 6)],
          Flexible(child: label),
        ],
      );
    }
    // The lens magnifies what it passes over.
    child = Transform.scale(scale: 1 + 0.10 * lift * emphasis, child: child);
    if (pressed) child = Opacity(opacity: 0.55, child: child);
    Widget cell = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Center(child: child),
    );
    final tip = segment.tooltip ?? (iconsOnly ? segment.label : null);
    if (tip != null) cell = Tooltip(message: tip, child: cell);
    return Semantics(
      button: true,
      selected: selected,
      label: segment.label,
      excludeSemantics: true,
      onTap: onTap,
      child: cell,
    );
  }
}

/// Small status capsule ("阅读中", "已保存").
class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.label, this.tone = StatusTone.neutral, this.icon, this.dot = false});

  final String label;
  final StatusTone tone;
  final IconData? icon;
  final bool dot;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final scheme = context.scheme;
    final (bg, fg) = switch (tone) {
      StatusTone.success => (colors.successContainer, colors.onSuccessContainer),
      StatusTone.warning => (colors.warningContainer, colors.onWarningContainer),
      StatusTone.accent => (scheme.primary, scheme.onPrimary),
      StatusTone.neutral => (colors.level(context.raisedSurfaceLevel), scheme.onSurfaceVariant),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: ShapeDecoration(color: bg, shape: const StadiumBorder()),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ],
          if (icon != null) ...[Icon(icon, size: 13, color: fg), const SizedBox(width: 4)],
          Text(
            label,
            style: TextStyle(color: fg, fontSize: 11.5, fontWeight: FontWeight.w600, height: 1.2),
          ),
        ],
      ),
    );
  }
}

enum StatusTone { neutral, success, warning, accent }

/// A colour swatch with an animated selection ring.
class ColorDot extends StatelessWidget {
  const ColorDot({super.key, required this.color, required this.selected, required this.onTap, this.size = 26, this.tooltip});

  final Color color;
  final bool selected;
  final VoidCallback onTap;
  final double size;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    Widget dot = ElasticPress(
      onTap: onTap,
      pressedScale: 1.18,
      builder: (context, press) => SpringBuilder(
        value: selected ? 1 : 0,
        spring: Motion.spatialFast,
        builder: (context, v, _) => Container(
          width: size,
          height: size,
          padding: EdgeInsets.all(2.6 * v.clamp(0.0, 1.0)),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: scheme.onSurface.withValues(alpha: 0.85 * v.clamp(0.0, 1.0)), width: 2),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.black.withValues(alpha: 0.08)),
            ),
          ),
        ),
      ),
    );
    if (tooltip != null) dot = Tooltip(message: tooltip!, child: dot);
    return dot;
  }
}
