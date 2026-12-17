import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Motion system for Lumina — Material 3 Expressive springs fused with the
/// fluid, interruptible "liquid" feel of glass.
///
/// Everything that moves in the app is driven either by:
///  * [SpringAnimator] / [SpringBuilder] — physically based, velocity
///    preserving and retargetable mid-flight (no visual discontinuities when
///    the user changes their mind halfway through an animation), or
///  * [SpringCurve] — a curve sampled from the same springs for widgets that
///    only accept a curve + duration (implicit animations, page routes).
abstract final class Motion {
  // Material 3 Expressive spring tokens (stiffness / damping ratio from spec).
  static const SpringDescription spatialFast = Springs.expressiveFastSpatial;
  static const SpringDescription spatial = Springs.expressiveDefaultSpatial;
  static const SpringDescription spatialSlow = Springs.expressiveSlowSpatial;
  static const SpringDescription effectsFast = Springs.expressiveFastEffects;
  static const SpringDescription effects = Springs.expressiveDefaultEffects;
  static const SpringDescription effectsSlow = Springs.expressiveSlowEffects;
  static const SpringDescription standard = Springs.standardDefaultSpatial;

  /// A gently bouncy spring used for glass droplets that slide and stretch.
  static final SpringDescription liquid = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 520,
    ratio: 0.74,
  );

  /// A soft, heavier spring for large surfaces (sheets, page transitions).
  static final SpringDescription surface = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 260,
    ratio: 0.86,
  );

  /// Critically damped spring for opacity / blur / colour.
  static final SpringDescription fade = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 900,
    ratio: 1.0,
  );

  // Curve approximations of the springs, for implicit widgets.
  static final SpringCurve spatialCurve = SpringCurve(spatial);
  static final SpringCurve spatialFastCurve = SpringCurve(spatialFast);
  static final SpringCurve liquidCurve = SpringCurve(liquid);
  static final SpringCurve surfaceCurve = SpringCurve(surface);
  static const Curve emphasized = Curves.easeInOutCubicEmphasized;
  static const Curve decelerate = Cubic(0.05, 0.7, 0.1, 1.0);
  static const Curve accelerate = Cubic(0.3, 0.0, 0.8, 0.15);

  static const Duration short = Duration(milliseconds: 160);
  static const Duration medium = Duration(milliseconds: 300);
  static const Duration long = Duration(milliseconds: 460);
  static const Duration extraLong = Duration(milliseconds: 620);

  /// True when the platform asked us to minimise motion.
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;
}

/// The menu and its trigger share this clock. Their outlines coincide before
/// the live trigger starts painting through the overlay.
abstract final class MenuReturnMotion {
  static const duration = Duration(milliseconds: 320);
  static const travel = Cubic(.30, 0, .26, 1);
  static const _docked = .74;
  static const _buttonVisible = .92;
  static const toButton = Interval(0, _docked, curve: travel);
  static const revealButton = Interval(_docked, _buttonVisible, curve: Curves.easeInOut);
  static const releaseGlyph = Interval(_buttonVisible, 1, curve: Curves.easeInOut);

  static double progress(double raw, double start) => start <= 0 ? 1 : (1 - raw / start).clamp(0.0, 1.0);
}

/// A [Curve] sampled from a damped spring released from rest at 0 towards 1.
///
/// The curve is normalised over [settleDuration] so that `transform(1) == 1`.
/// Use [settleDuration] as the animation duration for physically faithful
/// timing.
class SpringCurve extends Curve {
  SpringCurve(this.spring, {this.tolerance = 0.0015})
    : settleDuration = _estimateSettle(spring, tolerance);

  final SpringDescription spring;
  final double tolerance;
  final Duration settleDuration;

  late final SpringSimulation _sim = SpringSimulation(spring, 0, 1, 0);

  static Duration _estimateSettle(SpringDescription spring, double tol) {
    final sim = SpringSimulation(spring, 0, 1, 0);
    var t = 0.0;
    var lastOutside = 0.0;
    const step = 1 / 240;
    while (t < 3.0) {
      final x = sim.x(t);
      final v = sim.dx(t);
      if ((x - 1).abs() > tol || v.abs() > tol * 8) lastOutside = t;
      t += step;
    }
    final seconds = math.max(0.12, lastOutside + step);
    return Duration(microseconds: (seconds * 1e6).round());
  }

  @override
  double transformInternal(double t) {
    final seconds = settleDuration.inMicroseconds / 1e6;
    return _sim.x(t * seconds);
  }
}

/// Imperative, velocity-preserving spring animation of a single scalar.
///
/// Calling [animateTo] while a previous animation is still running continues
/// from the current position *and velocity* — the key to motion that feels
/// continuous when interrupted.
class SpringAnimator {
  SpringAnimator({
    required TickerProvider vsync,
    double value = 0,
    this.spring,
  }) : controller = AnimationController.unbounded(vsync: vsync, value: value);

  final AnimationController controller;
  SpringDescription? spring;

  Animation<double> get animation => controller;
  double get value => controller.value;
  double get velocity => controller.velocity;
  bool get isAnimating => controller.isAnimating;
  double? _target;
  double get target => _target ?? controller.value;

  TickerFuture animateTo(
    double target, {
    SpringDescription? spring,
    double? velocity,
    bool reduceMotion = false,
  }) {
    _target = target;
    if (reduceMotion) {
      controller.value = target;
      return TickerFuture.complete();
    }
    final desc = spring ?? this.spring ?? Motion.spatial;
    final sim = SpringSimulation(
      desc,
      controller.value,
      target,
      velocity ?? controller.velocity,
      tolerance: const Tolerance(distance: 0.0005, velocity: 0.005),
    );
    return controller.animateWith(sim);
  }

  void jumpTo(double value) {
    _target = value;
    controller.stop();
    controller.value = value;
  }

  void addListener(VoidCallback listener) => controller.addListener(listener);
  void removeListener(VoidCallback listener) =>
      controller.removeListener(listener);

  void dispose() => controller.dispose();
}

/// Declarative spring animation of a double — like [TweenAnimationBuilder]
/// but physically based and retargetable without discontinuities.
class SpringBuilder extends StatefulWidget {
  const SpringBuilder({
    super.key,
    required this.value,
    required this.builder,
    this.spring,
    this.from,
    this.child,
  });

  final double value;
  final double? from;
  final SpringDescription? spring;
  final ValueWidgetBuilder<double> builder;
  final Widget? child;

  @override
  State<SpringBuilder> createState() => _SpringBuilderState();
}

class _SpringBuilderState extends State<SpringBuilder>
    with SingleTickerProviderStateMixin {
  late final SpringAnimator _anim = SpringAnimator(
    vsync: this,
    value: widget.from ?? widget.value,
    spring: widget.spring,
  );

  @override
  void initState() {
    super.initState();
    if (widget.from != null && widget.from != widget.value) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _go();
      });
    }
  }

  void _go() {
    _anim.animateTo(
      widget.value,
      spring: widget.spring,
      reduceMotion: Motion.reduced(context),
    );
  }

  @override
  void didUpdateWidget(covariant SpringBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _go();
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim.animation,
      builder: (context, child) => widget.builder(context, _anim.value, child),
      child: widget.child,
    );
  }
}

/// Animates its child's size with a spring (continuous, interruptible),
/// clipping overflow while the size morphs — used for glass capsules that
/// grow and shrink as their contents change.
class SpringSize extends StatefulWidget {
  const SpringSize({
    super.key,
    required this.child,
    this.spring,
    this.alignment = Alignment.center,
    this.clip = true,
  });

  final Widget child;
  final SpringDescription? spring;
  final AlignmentGeometry alignment;
  final bool clip;

  @override
  State<SpringSize> createState() => _SpringSizeState();
}

class _SpringSizeState extends State<SpringSize> with TickerProviderStateMixin {
  late final SpringAnimator _w = SpringAnimator(vsync: this, value: -1);
  late final SpringAnimator _h = SpringAnimator(vsync: this, value: -1);

  @override
  void dispose() {
    _w.dispose();
    _h.dispose();
    super.dispose();
  }

  void _onChildSize(Size size) {
    final reduce = Motion.reduced(context);
    final spring = widget.spring ?? Motion.liquid;
    if (_w.value < 0) {
      _w.jumpTo(size.width);
      _h.jumpTo(size.height);
      setState(() {});
      return;
    }
    if ((_w.target - size.width).abs() > 0.1) {
      _w.animateTo(size.width, spring: spring, reduceMotion: reduce);
    }
    if ((_h.target - size.height).abs() > 0.1) {
      _h.animateTo(size.height, spring: spring, reduceMotion: reduce);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_w.animation, _h.animation]),
      builder: (context, child) {
        final measuring = _MeasureSize(onSize: _onChildSize, child: child!);
        if (_w.value < 0) {
          return Offstage(offstage: false, child: measuring);
        }
        final box = _SpringSizeBox(
          width: math.max(0, _w.value),
          height: math.max(0, _h.value),
          alignment: widget.alignment.resolve(Directionality.of(context)),
          child: measuring,
        );
        return widget.clip ? ClipRect(child: box) : box;
      },
      child: widget.child,
    );
  }
}

class _MeasureSize extends SingleChildRenderObjectWidget {
  const _MeasureSize({required this.onSize, required super.child});

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureSize(onSize);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasureSize renderObject) {
    renderObject.onSize = onSize;
  }
}

class _RenderMeasureSize extends RenderProxyBox {
  _RenderMeasureSize(this.onSize);

  ValueChanged<Size> onSize;
  Size? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (_last != size) {
      _last = size;
      final s = size;
      WidgetsBinding.instance.addPostFrameCallback((_) => onSize(s));
    }
  }
}

/// Lays out its child unconstrained (loosely, up to incoming max) and reports
/// an animated size, aligning the child inside it.
class _SpringSizeBox extends SingleChildRenderObjectWidget {
  const _SpringSizeBox({
    required this.width,
    required this.height,
    required this.alignment,
    required super.child,
  });

  final double width;
  final double height;
  final Alignment alignment;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSpringSizeBox(width, height, alignment);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSpringSizeBox renderObject,
  ) {
    renderObject
      ..animWidth = width
      ..animHeight = height
      ..alignment = alignment;
  }
}

class _RenderSpringSizeBox extends RenderShiftedBox {
  _RenderSpringSizeBox(this._w, this._h, this._alignment) : super(null);

  double _w;
  double _h;
  Alignment _alignment;

  set animWidth(double v) {
    if (v == _w) return;
    _w = v;
    markNeedsLayout();
  }

  set animHeight(double v) {
    if (v == _h) return;
    _h = v;
    markNeedsLayout();
  }

  set alignment(Alignment v) {
    if (v == _alignment) return;
    _alignment = v;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    size = constraints.constrain(Size(_w, _h));
    if (child == null) return;
    child.layout(constraints.loosen(), parentUsesSize: true);
    final parentData = child.parentData! as BoxParentData;
    parentData.offset = _alignment.alongOffset(size - child.size as Offset);
  }
}

/// Small helper that fades + slides + scales a widget in when it is first
/// built, using springs — used for staggered entrances.
class SpringEntrance extends StatefulWidget {
  const SpringEntrance({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.offset = const Offset(0, 24),
    this.scale = 0.96,
    this.spring,
  });

  final Widget child;
  final Duration delay;
  final Offset offset;
  final double scale;
  final SpringDescription? spring;

  @override
  State<SpringEntrance> createState() => _SpringEntranceState();
}

class _SpringEntranceState extends State<SpringEntrance>
    with SingleTickerProviderStateMixin {
  late final SpringAnimator _t = SpringAnimator(vsync: this, value: 0);

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(widget.delay, () {
      if (!mounted) return;
      _t.animateTo(
        1,
        spring: widget.spring ?? Motion.surface,
        reduceMotion: Motion.reduced(context),
      );
    });
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _t.animation,
      builder: (context, child) {
        final v = _t.value;
        final o = v.clamp(0.0, 1.0);
        return Opacity(
          opacity: o,
          child: Transform.translate(
            offset: widget.offset * (1 - v),
            child: Transform.scale(
              scale: widget.scale + (1 - widget.scale) * v,
              child: child,
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

// ---------------------------------------------------------------------------
// Liquid physics: hand-integrated springs whose targets may move every frame
// ---------------------------------------------------------------------------

/// Stiffness and damping ratio of a unit-mass spring.
@immutable
class SpringSpec {
  const SpringSpec(this.stiffness, this.dampingRatio);

  /// Perceptual duration and bounce (0 = critically damped), the way design
  /// tools describe springs.
  factory SpringSpec.duration(int milliseconds, {double bounce = 0}) {
    final t = milliseconds / 1000;
    return SpringSpec(4 * math.pi * math.pi / (t * t), bounce >= 0 ? 1 - bounce : 1 / (1 + bounce));
  }

  final double stiffness;
  final double dampingRatio;
}

/// Spring tokens for liquid controls (values measured on iOS 27 and
/// FlClash's controls; independently implemented).
abstract final class LiquidSprings {
  /// Finger down: the glass swells.
  static const press = SpringSpec(311, 0.593);

  /// A lens chasing the finger.
  static const follow = SpringSpec(1024, 0.9);

  /// A lens rising off its track / settling back.
  static final lift = SpringSpec.duration(250);

  /// A lens gliding to a tapped destination.
  static final travel = SpringSpec.duration(400, bounce: 0.15);

  /// The wobble of a moving droplet.
  static const jelly = SpringSpec(100, 0.4);

  /// Dropping onto the nearest stop after a drag.
  static final settle = SpringSpec.duration(500, bounce: 0.32);

  static final hover = SpringSpec.duration(260, bounce: 0.18);
  static final glowIn = SpringSpec.duration(100);
  static final glowOut = SpringSpec.duration(500);

  /// A switch thumb crossing its track.
  static final toggle = SpringSpec.duration(320, bounce: 0.22);

  /// A menu growing out of its button / melting back.
  static const droplet = SpringSpec(400, 0.754);
  static const dropletReturn = SpringSpec(165, 0.8);
}

/// A scalar on a damped spring, integrated by hand so the target (and the
/// spring itself) can change on any frame without restarting the motion.
class SpringValue {
  SpringValue(double value, {this.spec = const SpringSpec(400, 1), this.epsilon = 0.001})
    : _value = value,
      _target = value;

  double _value;
  double _target;
  SpringSpec spec;
  double velocity = 0;

  /// Distance (and a tenth of the speed) under which the spring is at rest.
  final double epsilon;

  double get value => _value;
  double get target => _target;

  bool get isSettled => (_value - _target).abs() <= epsilon && velocity.abs() <= epsilon * 10;

  /// Retargets, keeping the current position and velocity.
  void animateTo(double target, [SpringSpec? spec]) {
    _target = target;
    if (spec != null) this.spec = spec;
  }

  void jumpTo(double value) {
    _value = value;
    _target = value;
    velocity = 0;
  }

  void step(double dt) {
    if (isSettled) {
      _value = _target;
      velocity = 0;
      return;
    }
    final k = spec.stiffness;
    final c = 2 * spec.dampingRatio * math.sqrt(k);
    var remaining = dt;
    while (remaining > 1e-6) {
      final h = math.min(remaining, 1 / 480);
      velocity += (-k * (_value - _target) - c * velocity) * h;
      _value += velocity * h;
      remaining -= h;
    }
  }
}

/// Drives a set of [SpringValue]s from one ticker and notifies listeners
/// every frame; stops itself once everything has settled.
class LiquidMotion extends ChangeNotifier {
  LiquidMotion({required TickerProvider vsync, this.beforeStep}) {
    _ticker = vsync.createTicker(_tick);
  }

  late final Ticker _ticker;
  final List<SpringValue> _springs = [];
  Duration? _last;

  /// Called each frame before integrating (couple springs here, e.g. a
  /// jelly stretch that follows a position's speed).
  void Function(double dt)? beforeStep;

  /// When set, springs jump straight to their targets.
  bool reduceMotion = false;

  SpringValue spring(double value, {SpringSpec spec = const SpringSpec(400, 1), double epsilon = 0.001}) {
    final s = SpringValue(value, spec: spec, epsilon: epsilon);
    _springs.add(s);
    return s;
  }

  bool get isActive => _ticker.isActive;

  /// Starts (or keeps) the simulation running after targets changed.
  void kick() {
    if (reduceMotion) {
      for (final s in _springs) {
        s.jumpTo(s.target);
      }
      notifyListeners();
      return;
    }
    if (!_ticker.isActive) {
      _last = null;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final last = _last;
    final dt = last == null ? 1 / 120 : math.min((elapsed - last).inMicroseconds / 1e6, 1 / 30);
    _last = elapsed;
    beforeStep?.call(dt);
    var moving = false;
    for (final s in _springs) {
      s.step(dt);
      if (s.isSettled) {
        // Paint the exact destination on the final tick, including after a reversal.
        s.jumpTo(s.target);
      } else {
        moving = true;
      }
    }
    notifyListeners();
    if (!moving) _ticker.stop();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

/// A highlight that moves between the items of a row or list (a hovered row,
/// a pressed action). Instead of jumping to the next item it glides there,
/// its leading edge ahead and its trailing edge behind like a drop, and it
/// only fades once the pointer has left. Spans are in the caller's units
/// (pixels, or items).
class GlidingHighlight {
  GlidingHighlight(this._motion, {double epsilon = .05})
    : start = _motion.spring(0, spec: lead, epsilon: epsilon),
      end = _motion.spring(0, spec: lead, epsilon: epsilon),
      alpha = _motion.spring(0, spec: LiquidSprings.hover, epsilon: .002);

  /// The edge moving ahead, and the one following it.
  static const lead = SpringSpec(900, .86), trail = SpringSpec(380, .8);

  final LiquidMotion _motion;
  final SpringValue start, end, alpha;
  bool _inside = false;

  /// Whether a pointer is over the items (the highlight may still be fading).
  bool get inside => _inside;

  /// Moves onto [from]–[to], showing at [strength]; 0 keeps following
  /// unseen (over an item already marked some other way). Arriving from
  /// outside with nothing showing, it appears in place; otherwise it glides.
  void moveTo(double from, double to, {double strength = 1}) {
    if (!_inside && alpha.value < .02) {
      start.jumpTo(from);
      end.jumpTo(to);
    } else if (from != start.target || to != end.target) {
      final forward = from > start.target;
      start.animateTo(from, forward ? trail : lead);
      end.animateTo(to, forward ? lead : trail);
    }
    _inside = true;
    alpha.animateTo(strength, LiquidSprings.hover);
    _motion.kick();
  }

  /// The pointer left: fade where it is.
  void leave() {
    _inside = false;
    alpha.animateTo(0, LiquidSprings.hover);
    _motion.kick();
  }
}

/// Rubber-band resistance past an edge: grows ever slower towards [limit].
double rubberBand(double overshoot, double limit) {
  if (overshoot == 0 || limit <= 0) return 0;
  final pull = limit * (1 - 1 / (overshoot.abs() * 0.55 / limit + 1));
  return overshoot.sign * pull;
}
