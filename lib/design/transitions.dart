import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'motion.dart';

/// Route transitions: an iOS-style parallax push on phones (the page slides
/// in on a spring while the one below drifts back and dims), and a soft fade
/// through on desktop.
class LuminaPageTransitionsBuilder extends PageTransitionsBuilder {
  const LuminaPageTransitionsBuilder();

  @override
  Duration get transitionDuration => Motion.surfaceCurve.settleDuration;

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 380);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    if (desktop) {
      return _FadeThroughTransition(animation: animation, secondaryAnimation: secondaryAnimation, child: child);
    }
    return _ParallaxPush(animation: animation, secondaryAnimation: secondaryAnimation, child: child);
  }
}

class _ParallaxPush extends StatelessWidget {
  const _ParallaxPush({required this.animation, required this.secondaryAnimation, required this.child});

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final primary = CurvedAnimation(parent: animation, curve: Motion.surfaceCurve, reverseCurve: Curves.easeInCubic);
    final secondary = CurvedAnimation(parent: secondaryAnimation, curve: Motion.surfaceCurve, reverseCurve: Curves.easeInCubic);
    return AnimatedBuilder(
      animation: Listenable.merge([primary, secondary]),
      child: child,
      builder: (context, child) {
        final w = MediaQuery.sizeOf(context).width;
        final inX = (1 - primary.value) * w;
        final outX = -secondary.value * w * 0.28;
        return Stack(
          fit: StackFit.passthrough,
          children: [
            Transform.translate(
              offset: Offset(inX + outX, 0),
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.14 * secondary.value)),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    boxShadow: [
                      if (primary.value < 1)
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.12 * primary.value),
                          blurRadius: 24,
                          offset: const Offset(-6, 0),
                        ),
                    ],
                  ),
                  child: child,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _FadeThroughTransition extends StatelessWidget {
  const _FadeThroughTransition({required this.animation, required this.secondaryAnimation, required this.child});

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([animation, secondaryAnimation]),
      child: child,
      builder: (context, child) {
        final inT = Curves.easeOutCubic.transform(((animation.value - 0.25) / 0.75).clamp(0.0, 1.0));
        final outT = Curves.easeInCubic.transform((secondaryAnimation.value / 0.4).clamp(0.0, 1.0));
        return Opacity(
          opacity: (inT * (1 - outT)).clamp(0.0, 1.0),
          child: Transform.scale(scale: 0.965 + 0.035 * inT + 0.02 * outT, child: child),
        );
      },
    );
  }
}

/// Switches sibling pages along their order (the dock's tabs): the new page
/// glides in from the side it lies on while the old one drifts the other way
/// and fades, both on a soft spring. Glass inside keeps refracting what is
/// really behind it while the pages move.
class DirectionalSwitcher extends StatefulWidget {
  const DirectionalSwitcher({super.key, required this.index, required this.child, this.distance = 96});

  /// Position of [child] in the page order; changing it with a new child key
  /// starts the transition.
  final int index;
  final Widget child;

  /// How far (at most) the incoming page travels.
  final double distance;

  @override
  State<DirectionalSwitcher> createState() => _DirectionalSwitcherState();
}

class _DirectionalSwitcherState extends State<DirectionalSwitcher> {
  static final _in = SpringCurve(SpringDescription.withDampingRatio(mass: 1, stiffness: 340, ratio: 0.86));
  double _dir = 1;

  @override
  void didUpdateWidget(covariant DirectionalSwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) _dir = (widget.index - oldWidget.index).sign.toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.child.key;
    final dir = _dir;
    final reduce = Motion.reduced(context);
    return AnimatedSwitcher(
      duration: reduce ? Duration.zero : _in.settleDuration,
      reverseDuration: reduce ? Duration.zero : const Duration(milliseconds: 260),
      switchInCurve: _in,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (current, previous) =>
          Stack(alignment: Alignment.topCenter, fit: StackFit.passthrough, children: [...previous, ?current]),
      transitionBuilder: (child, animation) =>
          _SlideFade(animation: animation, dir: dir, distance: widget.distance, incoming: child.key == current, child: child),
      child: widget.child,
    );
  }
}

class _SlideFade extends StatefulWidget {
  const _SlideFade({required this.animation, required this.dir, required this.distance, required this.incoming, required this.child});
  final Animation<double> animation;
  final double dir, distance;
  final bool incoming;
  final Widget child;
  @override
  State<_SlideFade> createState() => _SlideFadeState();
}

class _SlideFadeState extends State<_SlideFade> {
  ({double x, double opacity, double scale}) _last = (x: 0, opacity: 1, scale: 1);
  ({double x, double opacity, double scale}) _departure = (x: 0, opacity: 1, scale: 1);
  double _reverseAt = 1;
  late double _direction = widget.dir;

  @override
  void didUpdateWidget(_SlideFade old) {
    super.didUpdateWidget(old);
    if (old.incoming && !widget.incoming) {
      // Reverse from the pose that was actually on screen, even on a rapid
      // second tap while the previous page was still arriving.
      _departure = _last;
      _reverseAt = math.max(.00001, widget.animation.value);
      _direction = widget.dir;
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return AnimatedBuilder(
      animation: widget.animation,
      child: RepaintBoundary(child: widget.child),
      builder: (context, child) {
        final t = widget.animation.value;
        if (widget.incoming) {
          _last = (
            x: _direction * (1 - t) * math.min(width * .075, widget.distance),
            opacity: (t / .78).clamp(0.0, 1.0),
            scale: .987 + .013 * t,
          );
        } else {
          final out = (1 - t / _reverseAt).clamp(0.0, 1.0);
          final target = -_direction * math.min(width * .04, widget.distance * .5);
          _last = (
            x: _departure.x + (target - _departure.x) * out,
            opacity: _departure.opacity * (1 - out),
            scale: _departure.scale + (.985 - _departure.scale) * out,
          );
        }
        return IgnorePointer(
          ignoring: !widget.incoming,
          child: ExcludeSemantics(
            excluding: !widget.incoming,
            child: Opacity(
              opacity: _last.opacity,
              child: Transform.translate(
                offset: Offset(_last.x, 0),
                child: Transform.scale(scale: _last.scale, child: child),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Pages switched from a tab bar. Each is built on its first visit and kept
/// (offstage) after, so coming back neither rebuilds it nor reloads what it
/// shows, and it keeps its scroll position.
///
/// On a switch the page being left is frozen into a snapshot and drawn on
/// top, where it slides a little away from the new page and fades out,
/// uncovering the new page, which stays in place underneath. No live glass
/// moves: a page of glass cards that slid or scaled would have every pane
/// re-sampled and re-blurred on every frame of the switch. Switching back
/// to a page still on its way out brings it straight back.
class PageDeck extends StatefulWidget {
  const PageDeck({super.key, required this.index, required this.builder, this.distance = 96});

  /// The page shown; changing it starts the switch.
  final int index;
  final IndexedWidgetBuilder builder;

  /// How far (at most) a page travels as it leaves.
  final double distance;

  static const leaveDuration = Duration(milliseconds: 300);

  @override
  State<PageDeck> createState() => _PageDeckState();
}

class _DeckPage {
  _DeckPage(TickerProvider vsync) : leave = AnimationController(vsync: vsync, duration: PageDeck.leaveDuration);

  /// 0 in place, 1 gone.
  final AnimationController leave;
  final snapshot = SnapshotController();

  /// The way it travels as it leaves.
  double dir = -1;

  void dispose() {
    leave.dispose();
    snapshot.dispose();
  }
}

class _PageDeckState extends State<PageDeck> with TickerProviderStateMixin {
  final _pages = <int, _DeckPage>{};

  /// Paint order, bottom first: the page switched to sits under those leaving.
  final _order = <int>[];
  late int _current = widget.index;
  late Listenable _motion;

  @override
  void initState() {
    super.initState();
    _add(_current);
    _order.add(_current);
    _motion = _listen();
  }

  _DeckPage _add(int i) => _pages.putIfAbsent(i, () {
    final page = _DeckPage(this);
    page.leave.addStatusListener((status) => _onLeaveStatus(i, status));
    return page;
  });

  Listenable _listen() => Listenable.merge([for (final p in _pages.values) p.leave]);

  void _onLeaveStatus(int i, AnimationStatus status) {
    if (!mounted) return;
    final page = _pages[i]!;
    if (status == AnimationStatus.completed || status == AnimationStatus.dismissed) {
      // Gone, or back in place: live again (or offstage).
      page.snapshot.allowSnapshotting = false;
      setState(() {
        if (status == AnimationStatus.completed && i != _current) _order.remove(i);
      });
    }
  }

  @override
  void didUpdateWidget(covariant PageDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.index;
    if (next == _current) return;
    final previous = _current;
    final dir = (next - previous).sign.toDouble();
    _current = next;
    final reduce = Motion.reduced(context);

    // The page left is frozen and moves off on top.
    final left = _pages[previous]!;
    left.dir = -dir;
    if (reduce) {
      left.leave.value = 1;
    } else {
      left.snapshot.allowSnapshotting = true;
      left.leave.forward();
      _order
        ..remove(previous)
        ..add(previous);
    }

    // The page switched to: back from its way out, or uncovered underneath.
    final known = _pages.containsKey(next);
    final page = _add(next);
    if (known && page.leave.value > 0 && _order.contains(next)) {
      if (reduce) {
        page.leave.value = 0;
      } else {
        page.leave.reverse();
      }
    } else {
      page.leave.value = 0;
      page.snapshot.allowSnapshotting = false;
      _order
        ..remove(next)
        ..insert(0, next);
    }
    if (!known) _motion = _listen();
  }

  @override
  void dispose() {
    for (final page in _pages.values) {
      page.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final travel = math.min(width * .05, widget.distance * .6);
    // Built here, not per frame: the motion below rebuilds only the frames.
    final children = {for (final i in _pages.keys) i: widget.builder(context, i)};
    return AnimatedBuilder(
      animation: _motion,
      builder: (context, _) {
        // Hidden pages first (they paint nothing), then the visible ones
        // bottom to top. Keyed, so reordering keeps every page's state.
        final hidden = [
          for (final i in _pages.keys)
            if (!_order.contains(i)) i,
        ]..sort();
        return Stack(
          fit: StackFit.passthrough,
          children: [
            for (final i in [...hidden, ..._order]) _slot(i, children[i]!, travel),
          ],
        );
      },
    );
  }

  /// One page, always under the same wrappers so its state survives being
  /// shown, frozen and hidden.
  Widget _slot(int i, Widget child, double travel) {
    final page = _pages[i]!;
    final current = i == _current;
    final l = page.leave.value;
    final visible = current || (_order.contains(i) && l < 1);
    final move = Curves.easeInOutCubic.transform(l);
    final fade = Curves.easeOut.transform(l);
    return Positioned.fill(
      key: ValueKey('page $i'),
      child: Offstage(
        offstage: !visible,
        child: TickerMode(
          enabled: current && l == 0,
          child: ExcludeFocus(
            excluding: !current,
            child: IgnorePointer(
              ignoring: !current,
              child: ExcludeSemantics(
                excluding: !current,
                child: Opacity(
                  opacity: (1 - fade).clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(page.dir * travel * move, 0),
                    child: SnapshotWidget(controller: page.snapshot, mode: SnapshotMode.permissive, autoresize: true, child: child),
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

/// Material "fade through" between siblings (used when switching shell
/// destinations): the old view fades out quickly, the new one fades in and
/// settles from a slight zoom.
class FadeThroughSwitcher extends StatelessWidget {
  const FadeThroughSwitcher({super.key, required this.child, this.duration = const Duration(milliseconds: 340)});

  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: duration,
      reverseDuration: const Duration(milliseconds: 160),
      switchInCurve: Motion.decelerate,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (current, previous) =>
          Stack(alignment: Alignment.topCenter, fit: StackFit.passthrough, children: [...previous, ?current]),
      transitionBuilder: (child, animation) {
        return FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: const Interval(0.3, 1)),
          child: ScaleTransition(scale: Tween(begin: 0.965, end: 1.0).animate(animation), child: child),
        );
      },
      child: child,
    );
  }
}
