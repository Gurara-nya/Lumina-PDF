import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'colors.dart';
import 'controls.dart';
import 'glass.dart';
import 'fold_layout.dart';
import 'motion.dart';
import 'tokens.dart';

// ---------------------------------------------------------------------------
// Glass menu anchored to the trigger outline
// ---------------------------------------------------------------------------

sealed class MenuEntry<T> {
  const MenuEntry();
}

class MenuItem<T> extends MenuEntry<T> {
  const MenuItem({
    required this.value,
    required this.label,
    this.icon,
    this.iconColor,
    this.subtitle,
    this.destructive = false,
    this.checked = false,
    this.enabled = true,
    this.shortcut,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Color? iconColor;
  final String? subtitle;
  final bool destructive;
  final bool checked;
  final bool enabled;
  final String? shortcut;
}

class MenuBranch<T> extends MenuEntry<T> {
  const MenuBranch({required this.label, required this.entries, this.icon});
  final String label;
  final List<MenuEntry<T>> entries;
  final IconData? icon;
}

class MenuDivider<T> extends MenuEntry<T> {
  const MenuDivider();
}

class MenuSection<T> extends MenuEntry<T> {
  const MenuSection(this.title);
  final String title;
}

Rect globalRectOf(BuildContext context) => glassActionAnchor(context)?.call() ?? Rect.zero;

/// The background is one continuous outline from the trigger to the menu.
Future<T?> showGlassMenu<T>({
  required BuildContext context,
  required Rect anchor,
  required List<MenuEntry<T>> entries,
  double width = 248,
  double? anchorRadius,
  Rect? Function()? returnAnchor,
  GlassMenuDrag? drag,
}) {
  final candidate = returnAnchor ?? glassActionAnchor(context);
  final measured = candidate?.call();
  final tracks =
      returnAnchor != null ||
      (measured != null &&
          (measured.topLeft - anchor.topLeft).distance < 1 &&
          (measured.bottomRight - anchor.bottomRight).distance < 1);
  final menu = _MenuSpec<T>(
    anchor,
    anchorRadius,
    tracks ? candidate : null,
    entries,
    width,
    Theme.of(context),
    GlassTheme.of(context),
    Motion.reduced(context),
  );
  final navigator = Navigator.of(context, rootNavigator: true);
  if (drag == null) return navigator.push<T>(_GlassMenuRoute(menu));
  return _showHeldMenu(navigator, ModalRoute.of(context), menu, drag);
}

class _MenuSpec<T> {
  const _MenuSpec(
    this.anchor,
    this.anchorRadius,
    this.returnAnchor,
    this.entries,
    this.width,
    this.theme,
    this.glass,
    this.reduced,
  );
  final Rect anchor;
  final double? anchorRadius;
  final Rect? Function()? returnAnchor;
  final List<MenuEntry<T>> entries;
  final double width;
  final ThemeData theme;
  final GlassThemeData glass;
  final bool reduced;
  Duration get opening => reduced ? Duration.zero : _openDuration;
  Duration get closing => reduced ? Duration.zero : _closeDuration;
}

/// Time for the opening springs to settle; the menu is usable at once.
const _openDuration = Duration(milliseconds: 560);
const _closeDuration = Duration(milliseconds: 300);

class _GlassMenuRoute<T> extends PopupRoute<T> {
  _GlassMenuRoute(this.menu, {this.start = 0, this.branch});
  final _MenuSpec<T> menu;
  final double start;
  final MenuBranch<T>? branch;
  final _surface = GlobalKey<_MenuSurfaceState<T>>();
  @override
  Widget buildModalBarrier() => ModalBarrier(
    color: Colors.transparent,
    semanticsLabel: barrierLabel,
    onDismiss: () {
      if (isCurrent) {
        _surface.currentState?._clearBranchHistory();
        navigator?.pop();
      }
    },
  );
  @override
  Color? get barrierColor => Colors.transparent;
  @override
  bool get barrierDismissible => true;
  @override
  String? get barrierLabel => '关闭菜单';
  @override
  Duration get transitionDuration => menu.opening;
  @override
  Duration get reverseTransitionDuration => menu.closing;
  @override
  AnimationController createAnimationController() => super.createAnimationController()..value = start;
  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) =>
      _MenuSurface<T>(
        key: _surface,
        menu: menu,
        animation: animation,
        initialBranch: branch,
        onPick: (v) => navigator?.pop(v),
      );
}

// Navigator.push cancels the pointer that opened a route. Use its overlay for
// the held gesture, then hand an uncommitted menu to the Navigator on release.
Future<T?> _showHeldMenu<T>(
  NavigatorState navigator,
  ModalRoute<dynamic>? owner,
  _MenuSpec<T> menu,
  GlassMenuDrag drag,
) {
  final result = Completer<T?>();
  final key = GlobalKey<_MenuSurfaceState<T>>();
  final motion = AnimationController(vsync: navigator, duration: menu.opening, reverseDuration: menu.closing);
  late final OverlayEntry entry;
  LocalHistoryEntry? history;
  var closing = false;
  void remove() {
    drag.detach();
    history?.remove();
    history = null;
    entry.remove();
    entry.dispose();
    motion.dispose();
  }

  void finish(T? value) {
    if (closing) return;
    closing = true;
    drag.detach();
    result.complete(value);
    motion.reverse().whenCompleteOrCancel(remove);
  }

  void keep() {
    if (closing) return;
    closing = true;
    final route = _GlassMenuRoute(menu, start: motion.value, branch: key.currentState?._branch);
    remove();
    if (navigator.mounted && (owner == null || owner.isCurrent)) {
      result.complete(navigator.push<T>(route));
    } else {
      result.complete(null);
    }
  }

  entry = OverlayEntry(
    builder: (context) => Stack(
      children: [
        ModalBarrier(color: Colors.transparent, onDismiss: () => finish(null), semanticsLabel: '关闭菜单'),
        _MenuSurface<T>(key: key, menu: menu, animation: motion, held: true, onPick: finish),
      ],
    ),
  );
  navigator.overlay!.insert(entry);
  history = LocalHistoryEntry(
    impliesAppBarDismissal: false,
    onRemove: () {
      history = null;
      finish(null);
    },
  );
  owner?.addLocalHistoryEntry(history!);
  drag.move = (p) => key.currentState?._body.currentState?.track(p);
  drag.cancel = () => finish(null);
  drag.end = (p) {
    if (closing) return;
    if ((p - drag.origin).distance < 9) {
      keep();
      return;
    }
    final hit = key.currentState?._body.currentState?.release(p);
    if (!closing) {
      if (hit == true || menu.anchor.contains(p)) {
        keep();
      } else {
        finish(null);
      }
    }
  };
  motion.forward();
  return result.future;
}

class _MenuSurface<T> extends StatefulWidget {
  const _MenuSurface({
    super.key,
    required this.menu,
    required this.animation,
    required this.onPick,
    this.held = false,
    this.initialBranch,
  });
  final _MenuSpec<T> menu;
  final Animation<double> animation;
  final ValueChanged<T> onPick;
  final bool held;
  final MenuBranch<T>? initialBranch;
  @override
  State<_MenuSurface<T>> createState() => _MenuSurfaceState<T>();
}

class _MenuSurfaceState<T> extends State<_MenuSurface<T>> with SingleTickerProviderStateMixin {
  final _body = GlobalKey<_MenuBodyState<T>>();
  late MenuBranch<T>? _branch = widget.initialBranch;
  LocalHistoryEntry? _branchHistory;

  /// The outline as last drawn (global), before and after touch deformation.
  Rect? _lastRect, _restRect;
  double _lastRadius = 0;

  /// Where the outline was, and the animation value, when closing began.
  Rect? _closeFrom;
  double? _closeRaw;
  double _closeRadius = 0;

  // A finger on the menu: the glass swells a little, lights up under the
  // finger, and stretches towards a finger dragged past its edge, settling
  // back with a wobble on release (the same feel as glass buttons).
  late final LiquidMotion _touch = LiquidMotion(vsync: this);
  late final SpringValue _swell = _touch.spring(0, spec: LiquidSprings.press);
  late final SpringValue _pullX = _touch.spring(0, spec: LiquidSprings.follow, epsilon: .01);
  late final SpringValue _pullY = _touch.spring(0, spec: LiquidSprings.follow, epsilon: .01);
  late final SpringValue _glow = _touch.spring(0, spec: LiquidSprings.glowIn);
  late final Listenable _motion = Listenable.merge([widget.animation, _touch]);
  static final _release = SpringSpec.duration(420, bounce: .34);
  Offset? _finger;
  bool _pressed = false, _engaged = false;

  // Opening: each edge of the outline runs on its own spring from the
  // trigger to its place. The edge that travels furthest leads and
  // overshoots a little, the near edge trails, so the glass shoots out like
  // a drop and settles. Closing pulls the edges back the same way, firmer,
  // and always lands on the trigger, however early the menu was closed.
  static double get _openSeconds => _openDuration.inMicroseconds / 1e6;
  static const _retractSeconds = .3;
  static SpringSimulation _unit(double stiffness, double ratio) =>
      SpringSimulation(SpringDescription.withDampingRatio(mass: 1, stiffness: stiffness, ratio: ratio), 0, 1, 0);
  static final _lead = _unit(420, .66), _trail = _unit(250, .9), _side = _unit(330, .78);
  static final _retractLead = _unit(720, .92), _retractTrail = _unit(560, 1);

  /// A retracting edge's progress, scaled to arrive exactly at the end.
  static double _retract(SpringSimulation s, double t) => s.x(t) / s.x(_retractSeconds);

  /// Moves an edge [x] of the way, softening any overshoot past [to].
  static double _edge(double from, double to, double x) {
    final v = from + (to - from) * x;
    final dir = (to - from).sign;
    final over = (v - to) * dir;
    return over > 0 ? to + dir * rubberBand(over, 18) : v;
  }

  static Rect _spring(Rect from, Rect to, double t, {required bool below, required bool alignRight, bool retract = false}) {
    final lead = retract ? _retractLead : _lead, trail = retract ? _retractTrail : _trail;
    final side = retract ? _retractTrail : _side;
    double x(SpringSimulation s) => retract ? _retract(s, t) : s.x(t);
    return Rect.fromLTRB(
      _edge(from.left, to.left, x(alignRight ? side : trail)),
      _edge(from.top, to.top, x(below ? trail : lead)),
      _edge(from.right, to.right, x(alignRight ? trail : side)),
      _edge(from.bottom, to.bottom, x(below ? lead : trail)),
    );
  }

  double _sourceRadius(Rect rect) => math.min(
    rect.shortestSide / 2,
    widget.menu.anchorRadius ?? (rect.shortestSide > 72 ? 24 : rect.shortestSide / 2),
  );

  void _registerBack() {
    if (widget.held || _branch == null || _branchHistory != null) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    final entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        if (_branchHistory == null) return;
        _branchHistory = null;
        if (mounted && _branch != null) setState(() => _branch = null);
      },
    );
    _branchHistory = entry;
    route.addLocalHistoryEntry(entry);
  }

  void _animationStatus(AnimationStatus status) {
    if (status == AnimationStatus.reverse) {
      _closeRaw = widget.animation.value;
      _closeFrom = _restRect ?? _lastRect;
      _closeRadius = _lastRadius;
    } else if (status == AnimationStatus.forward) {
      _closeRaw = null;
      _closeFrom = null;
    }
    if (status == AnimationStatus.completed && widget.held) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _body.currentState?.refreshHeldPosition();
      });
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_animationStatus);
    _touch.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_animationStatus);
    if (widget.initialBranch != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _registerBack();
      });
    }
  }

  void _expand(MenuBranch<T>? branch) {
    if (_branch == branch) return;
    setState(() => _branch = branch);
    if (branch == null) {
      _branchHistory?.remove();
    } else {
      _registerBack();
    }
  }

  void _clearBranchHistory() {
    // Keep the expanded rows painted while the whole surface returns to the trigger.
    final entry = _branchHistory;
    _branchHistory = null;
    entry?.remove();
  }

  void _pick(T value) {
    _clearBranchHistory();
    widget.onPick(value);
  }

  /// A finger at [global] on (or dragged off) the menu; null when lifted.
  /// A hovering mouse only lights the glass.
  void _onFinger(Offset? global, {bool hover = false}) {
    _touch.reduceMotion = Motion.reduced(context);
    if (global == null) {
      if (_pressed) {
        _pressed = false;
        _engaged = false;
        _swell.animateTo(0, _release);
        _pullX.animateTo(0, LiquidSprings.jelly);
        _pullY.animateTo(0, LiquidSprings.jelly);
      }
      _glow.animateTo(0, LiquidSprings.glowOut);
      _touch.kick();
      return;
    }
    _finger = global;
    if (hover && !_pressed) {
      _glow.animateTo(.3, LiquidSprings.hover);
      _touch.kick();
      return;
    }
    if (!_pressed) {
      _pressed = true;
      _glow.animateTo(1, LiquidSprings.glowIn);
    }
    final rest = _restRect;
    if (rest != null) {
      // A held menu opens under a finger that is still on its trigger: the
      // glass only follows once the finger has been on it.
      if (rest.contains(global)) _engaged = true;
      final dx = global.dx < rest.left ? global.dx - rest.left : (global.dx > rest.right ? global.dx - rest.right : 0.0);
      final dy = global.dy < rest.top ? global.dy - rest.top : (global.dy > rest.bottom ? global.dy - rest.bottom : 0.0);
      final limit = math.min(26.0, rest.shortestSide * .12);
      _swell.animateTo(_engaged ? 1 : 0, LiquidSprings.press);
      _pullX.animateTo(_engaged ? rubberBand(dx, limit) : 0, LiquidSprings.follow);
      _pullY.animateTo(_engaged ? rubberBand(dy, limit) : 0, LiquidSprings.follow);
    }
    _touch.kick();
  }

  @override
  Widget build(BuildContext context) {
    final menu = widget.menu;
    return FoldOverlay(
      anchor: menu.returnAnchor?.call()?.center ?? menu.anchor.center,
      builder: (context, region) => _page(context, widget.animation, menu.anchor.shift(-region.topLeft), region.topLeft),
    );
  }

  Widget _page(BuildContext context, Animation<double> animation, Rect anchor, Offset paneOrigin) {
    final menu = widget.menu;
    final capturedTheme = menu.theme;
    final entries = <MenuEntry<T>>[
      for (final e in menu.entries) ...[e, if (e is MenuBranch<T> && e == _branch) ...e.entries],
    ];
    final desktop = context.isDesktop;
    final itemH = desktop ? 36.0 : 46.0;
    double lineOf(TextStyle? s) => MediaQuery.textScalerOf(context).scale(s?.fontSize ?? 14) * (s?.height ?? 1.3);
    final titleLine = lineOf(capturedTheme.textTheme.bodyMedium);
    final subLine = lineOf(capturedTheme.textTheme.labelSmall);
    final sectionH = 12 + lineOf(capturedTheme.textTheme.labelSmall);
    double rowHeight(MenuEntry<T> e) => switch (e) {
      MenuItem(:final subtitle) => math.max(itemH, 12 + titleLine + (subtitle == null ? 0 : subLine)),
      MenuBranch() => math.max(itemH, 12 + titleLine),
      MenuDivider() => 9,
      MenuSection() => sectionH,
    };
    final rootHeight = 12.0 + menu.entries.fold<double>(0.0, (sum, e) => sum + rowHeight(e));
    final naturalHeight = 12.0 + entries.fold<double>(0.0, (sum, e) => sum + rowHeight(e));
    final screen = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final bottomInset = math.max(pad.bottom, MediaQuery.viewInsetsOf(context).bottom);
    final maxH = math.max(1.0, screen.height - pad.top - bottomInset - 24);
    final targetHeight = math.min(naturalHeight, maxH);
    final w = math.max(1.0, math.min(menu.width, screen.width - pad.horizontal - 24));
    final dark = capturedTheme.brightness == Brightness.dark;
    // Opening a submenu grows the glass on the same bouncy spring as the rows.
    return SpringBuilder(
      value: targetHeight,
      spring: _MenuBodyState.branchSpring,
      builder: (context, height, child) {
        final belowSpace = screen.height - bottomInset - 20 - anchor.bottom;
        final aboveSpace = anchor.top - pad.top - 20;
        final below = belowSpace >= rootHeight || (aboveSpace < rootHeight && belowSpace >= aboveSpace);
        final top = below ? anchor.bottom + 8 : anchor.top - 8 - height;
        final alignRight = anchor.center.dx > screen.width / 2;
        final left = (alignRight ? anchor.right - w : anchor.left).clamp(
          pad.left + 12.0,
          math.max(pad.left + 12.0, screen.width - pad.right - w - 12),
        );
        final target = Rect.fromLTWH(
          left.toDouble(),
          top.clamp(pad.top + 12, math.max(pad.top + 12, screen.height - bottomInset - height - 12)).toDouble(),
          w,
          height,
        );
        return Theme(
          data: capturedTheme,
          child: GlassTheme(
            data: menu.glass,
            child: AnimatedBuilder(
              animation: _motion,
              builder: (context, child) {
                final raw = animation.value;
                final closeRaw = _closeRaw, closeFrom = _closeFrom;
                final endRadius = math.min(22.0, target.shortestSide / 2);
                late final Rect rect;
                late final double r, content, surface, shadow;
                if (animation.status == AnimationStatus.reverse && closeRaw != null && closeFrom != null) {
                  final back = menu.returnAnchor?.call()?.shift(-paneOrigin) ?? anchor;
                  // How far the closing has run, whatever its duration (a
                  // menu closed while opening reverses for less time).
                  final u = closeRaw <= 0 ? 1.0 : (1 - raw / closeRaw).clamp(0.0, 1.0);
                  final t = u * _retractSeconds;
                  rect = _spring(closeFrom.shift(-paneOrigin), back, t, below: below, alignRight: alignRight, retract: true);
                  final p = _retract(_retractTrail, t).clamp(0.0, 1.0);
                  r = _closeRadius + (_sourceRadius(back) - _closeRadius) * p;
                  content = 1 - (u / .25).clamp(0.0, 1.0);
                  // Opaque while it shrinks into the trigger, then gone.
                  surface = ((1 - u) / .2).clamp(0.0, 1.0);
                  shadow = 1 - p;
                } else {
                  final t = raw * _openSeconds;
                  // Once open, exactly in place (the springs' last
                  // hundredths of a pixel would otherwise remain).
                  rect = raw >= 1 ? target : _spring(anchor, target, t, below: below, alignRight: alignRight);
                  final p = raw >= 1 ? 1.0 : _side.x(t).clamp(0.0, 1.0);
                  final start = _sourceRadius(anchor);
                  r = start + (endRadius - start) * p;
                  content = Curves.easeOut.transform(((t - .05) / .17).clamp(0.0, 1.0));
                  surface = (t / .04).clamp(0.0, 1.0);
                  shadow = p;
                }
                _lastRadius = r;
                _restRect = rect.shift(paneOrigin);
                // Touch deformation on top of the motion.
                final swell = _swell.value.clamp(0.0, 1.3);
                final pull = Offset(_pullX.value, _pullY.value);
                final drawn = stretchRect(rect, pull).inflate(2.5 * swell);
                _lastRect = drawn.shift(paneOrigin);
                final box = drawn.inflate(32);
                final finger = _finger;
                final scale = 1 + .010 * swell;
                return Stack(
                  children: [
                    Positioned.fromRect(
                      rect: box,
                      child: IgnorePointer(
                        child: Opacity(
                          opacity: surface,
                          child: GooGlass(
                            key: const ValueKey('menu morph surface'),
                            shape: GooShape.single(drawn.shift(-box.topLeft), r + 2.5 * swell),
                            captureBounds: target.expandToInclude(anchor).inflate(28).shift(-box.topLeft),
                            variant: GlassVariant.thick,
                            shadow: GlassShadow.menu,
                            shadowOpacity: shadow,
                            brightness: 1 + (dark ? .10 : .05) * swell,
                            glowAt: finger == null ? null : finger - paneOrigin - box.topLeft,
                            glow: _glow.value.clamp(0.0, 1.0) * .7,
                          ),
                        ),
                      ),
                    ),
                    Positioned.fromRect(
                      rect: drawn,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(r + 2.5 * swell),
                        child: OverflowBox(
                          alignment: below ? Alignment.topCenter : Alignment.bottomCenter,
                          minWidth: target.width,
                          maxWidth: target.width,
                          minHeight: target.height,
                          maxHeight: target.height,
                          child: Opacity(
                            opacity: content,
                            child: Transform.translate(
                              offset: pull * .3 + Offset(0, (below ? -4.0 : 4.0) * (1 - content)),
                              child: Transform.scale(
                                scale: scale * (.96 + .04 * content),
                                alignment: below ? Alignment.topCenter : Alignment.bottomCenter,
                                child: child,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
              child: child,
            ),
          ),
        );
      },
      child: _MenuBody<T>(
        key: _body,
        roots: menu.entries,
        entries: entries,
        itemHeight: itemH,
        branch: _branch,
        held: widget.held,
        visibleRect: () => _lastRect,
        onExpand: _expand,
        onPick: _pick,
        onFinger: _onFinger,
      ),
    );
  }
}

/// The rows of a glass menu under one liquid highlight: it glides between
/// rows (its leading edge first, so it stretches like a drop and settles),
/// follows a finger dragged across the menu, and choosing happens where the
/// finger lifts — press, slide, release.
class _MenuBody<T> extends StatefulWidget {
  const _MenuBody({
    super.key,
    required this.roots,
    required this.entries,
    required this.itemHeight,
    required this.branch,
    required this.visibleRect,
    required this.held,
    required this.onExpand,
    required this.onPick,
    required this.onFinger,
  });
  final List<MenuEntry<T>> roots, entries;
  final double itemHeight;
  final MenuBranch<T>? branch;
  final Rect? Function() visibleRect;
  final bool held;
  final ValueChanged<MenuBranch<T>?> onExpand;
  final ValueChanged<T> onPick;

  /// Where a pressing finger is (global), null once lifted; a hovering mouse
  /// reports with `hover`.
  final void Function(Offset? global, {bool hover}) onFinger;
  @override
  State<_MenuBody<T>> createState() => _MenuBodyState<T>();
}

class _MenuBodyState<T> extends State<_MenuBody<T>> with SingleTickerProviderStateMixin {
  static const _lead = SpringSpec(900, .86), _trail = SpringSpec(380, .8);
  late final LiquidMotion _motion = LiquidMotion(vsync: this);
  late final _top = _motion.spring(0, spec: _lead, epsilon: .05);
  late final _bottom = _motion.spring(0, spec: _lead, epsilon: .05);
  late final _alpha = _motion.spring(0, spec: LiquidSprings.hover, epsilon: .002);

  /// 0 for a hover platter, 1 while a finger holds the row: the platter
  /// lifts into a glass lens, as in the selection toolbar and tab bars.
  late final _lift = _motion.spring(0, spec: LiquidSprings.lift, epsilon: .002);

  /// Opening a submenu: the glass and its rows grow on one bouncy spring.
  static final branchSpring = SpringDescription.withDampingRatio(mass: 1, stiffness: 520, ratio: .74);
  final _scroll = ScrollController();
  final _stack = GlobalKey();
  final _rows = <MenuEntry<T>, GlobalKey>{};
  final _branchClips = <MenuBranch<T>, GlobalKey>{};
  MenuEntry<T>? _active;
  Timer? _dwell, _edgeScroll;
  Offset? _branchPoint, _lastPoint;
  int? _pointer;
  double _scrollStart = 0;

  @override
  void dispose() {
    _dwell?.cancel();
    _edgeScroll?.cancel();
    _motion.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Rect? _rowRect(MenuEntry<T> e) => _globalRect(_rows[e]);
  Rect? _globalRect(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  bool _enabled(MenuEntry<T> e) => switch (e) {
    MenuItem<T>() => e.enabled,
    MenuBranch<T>() => e.entries.isNotEmpty,
    _ => false,
  };
  MenuEntry<T>? _hit(Offset p) {
    if (widget.visibleRect()?.contains(p) != true) return null;
    final branch = widget.branch;
    final childArea = _globalRect(_branchClips[branch]);
    for (final row in widget.entries) {
      if (branch != null && branch.entries.contains(row) && childArea?.contains(p) != true) continue;
      if (_enabled(row) && _rowRect(row)?.contains(p) == true) return row;
    }
    return null;
  }

  void _light(MenuEntry<T>? e, {double strength = 1}) {
    if (e == _active && _alpha.target == (e == null ? 0 : strength)) return;
    _dwell?.cancel();
    final rect = e == null ? null : _rowRect(e);
    final stack = _stack.currentContext?.findRenderObject() as RenderBox?;
    if (rect != null && stack != null) {
      final top = stack.globalToLocal(rect.topLeft).dy;
      final bottom = top + rect.height;
      if (_active == null || _alpha.value < .02) {
        _top.jumpTo(top);
        _bottom.jumpTo(bottom);
      } else {
        final down = top > _top.target;
        _top.animateTo(top, down ? _trail : _lead);
        _bottom.animateTo(bottom, down ? _lead : _trail);
      }
      if (_active != e && (widget.held || _pointer != null)) lightHaptic();
    }
    _active = e;
    _alpha.animateTo(e == null ? 0 : strength, LiquidSprings.hover);
    _lift.animateTo(e != null && (widget.held || _pointer != null) ? 1 : 0, LiquidSprings.lift);
    _motion
      ..reduceMotion = Motion.reduced(context)
      ..kick();
  }

  void _expand(MenuBranch<T>? branch, Offset? point) {
    _dwell?.cancel();
    _branchPoint = point;
    _light(null);
    widget.onExpand(branch);
  }

  void refreshHeldPosition() {
    final p = _lastPoint;
    if (p != null) track(p);
  }

  void track(Offset p, {bool hover = false}) {
    _lastPoint = p;
    widget.onFinger(p, hover: hover);
    if (_branchPoint != null && (p - _branchPoint!).distance < 7) return;
    _branchPoint = null;
    final hit = _hit(p);
    final changed = hit != _active;
    _light(hit, strength: hover ? .65 : 1);
    if (changed && hit is MenuBranch<T> && hit != widget.branch) {
      _dwell = Timer(const Duration(milliseconds: 190), () {
        if (mounted && _active == hit) _expand(hit, _lastPoint);
      });
    }
    if (widget.held && !hover) _edge(p);
  }

  double _edgeStep(Offset p) {
    final box = widget.visibleRect();
    if (box == null || !box.contains(p)) return 0;
    if (p.dy < box.top + 18) return -6;
    if (p.dy > box.bottom - 18) return 6;
    return 0;
  }

  void _edge(Offset p) {
    if (_edgeStep(p) == 0 || !_scroll.hasClients) {
      _edgeScroll?.cancel();
      return;
    }
    if (_edgeScroll?.isActive == true) return;
    _edgeScroll = Timer.periodic(const Duration(milliseconds: 24), (timer) {
      final latest = _lastPoint;
      if (!mounted || !_scroll.hasClients || latest == null) {
        timer.cancel();
        return;
      }
      final pos = _scroll.position;
      final next = (pos.pixels + _edgeStep(latest)).clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if (next == pos.pixels) {
        timer.cancel();
        return;
      }
      _scroll.jumpTo(next);
      _light(_hit(latest));
    });
  }

  bool release(Offset p) {
    _dwell?.cancel();
    _edgeScroll?.cancel();
    widget.onFinger(null);
    if (_branchPoint != null && (p - _branchPoint!).distance < 7) return true;
    final hit = _hit(p);
    if (hit == null) {
      _light(null);
      return false;
    }
    _activate(hit, p);
    return true;
  }

  void _activate(MenuEntry<T> e, [Offset? p]) {
    if (e is MenuBranch<T>) {
      _expand(e == widget.branch ? null : e, p);
    }
    if (e is MenuItem<T> && e.enabled) {
      lightHaptic();
      widget.onPick(e.value);
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final rows = widget.entries.where(_enabled).toList();
    if (rows.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.tab) {
      final i = rows.indexWhere((e) => e == _active);
      final prev =
          key == LogicalKeyboardKey.arrowUp ||
          (key == LogicalKeyboardKey.tab && HardwareKeyboard.instance.isShiftPressed);
      final next = rows[(i < 0 ? (prev ? rows.length - 1 : 0) : (i + (prev ? -1 : 1)) % rows.length)];
      _light(next);
      final row = _rows[next]?.currentContext;
      if (row != null) {
        Scrollable.ensureVisible(
          row,
          alignmentPolicy: prev
              ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
              : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        );
      }
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.arrowRight) {
      final row = _active;
      if (row == null || (key == LogicalKeyboardKey.arrowRight && row is! MenuBranch<T>)) return KeyEventResult.ignored;
      _activate(row);
      if (row is MenuBranch<T>) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _light(widget.branch?.entries.where(_enabled).firstOrNull ?? row);
        });
      }
    } else if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.escape) {
      final branch = widget.branch;
      if (branch == null) return KeyEventResult.ignored;
      _expand(null, null);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _light(branch);
      });
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Focus(
      autofocus: !widget.held,
      onKeyEvent: _key,
      child: Material(
        type: MaterialType.transparency,
        child: MouseRegion(
          onHover: (e) { if (!widget.held && _pointer == null) track(e.position, hover: true); },
          onExit: (_) {
            if (_pointer == null && !widget.held) {
              _light(null);
              widget.onFinger(null);
            }
          },
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (e) {
              if (_pointer != null || widget.held) return;
              _pointer = e.pointer;
              _branchPoint = null;
              _scrollStart = _scroll.hasClients ? _scroll.offset : 0;
              _light(_hit(e.position));
              widget.onFinger(e.position);
            },
            onPointerMove: (e) {
              if (_pointer == e.pointer) track(e.position);
            },
            onPointerUp: (e) {
              if (_pointer != e.pointer) return;
              _pointer = null;
              widget.onFinger(null);
              if (!_scroll.hasClients || (_scroll.offset - _scrollStart).abs() <= 3) {
                release(e.position);
              } else {
                _light(null);
              }
            },
            onPointerCancel: (e) {
              if (_pointer == e.pointer) {
                _pointer = null;
                widget.onFinger(null);
                _light(null);
              }
            },
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Stack(
                key: _stack,
                children: [
                  AnimatedBuilder(
                    animation: _motion,
                    builder: (context, _) {
                      final a = _alpha.value.clamp(0.0, 1.0);
                      if (a <= .002) return const SizedBox.shrink();
                      final up = _lift.value.clamp(0.0, 1.2);
                      final lifted = up.clamp(0.0, 1.0);
                      final gx = 3.0 * up, gy = 1.5 * up;
                      final dark = Theme.of(context).brightness == Brightness.dark;
                      return Positioned(
                        left: 6 - gx,
                        right: 6 - gx,
                        top: _top.value - gy,
                        height: math.max(0.0, _bottom.value - _top.value) + 2 * gy,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            DecoratedBox(
                              key: const ValueKey('platter'),
                              decoration: ShapeDecoration(
                                color: scheme.onSurface.withValues(alpha: .12 * a * (1 - lifted)),
                                shape: Corners.shape(12 + gx),
                              ),
                            ),
                            if (up > .01)
                              IgnorePointer(
                                key: const ValueKey('lens'),
                                child: LiquidGlass(
                                  borderRadius: 12 + gx,
                                  variant: GlassVariant.selectionLens,
                                  tint: Colors.white,
                                  tintOpacity: (dark ? .05 : .10) * lifted,
                                  shadow: GlassShadow.lens,
                                  shadowOpacity: lifted * a,
                                  lensStrength: .35,
                                  magnify: .06 * lifted,
                                  lensBrightness: dark ? 1 + .3 * lifted : 1 + .04 * lifted,
                                  followPress: false,
                                  child: const SizedBox.expand(),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final e in widget.roots) ...[
                        _entry(context, e),
                        if (e is MenuBranch<T>)
                          SpringBuilder(
                            key: ObjectKey(e),
                            value: widget.branch == e ? 1.0 : 0.0,
                            spring: branchSpring,
                            builder: (context, v, _) => v <= .001
                                ? const SizedBox.shrink()
                                : ClipRect(
                                    key: _branchClips.putIfAbsent(e, GlobalKey.new),
                                    child: Align(
                                      alignment: Alignment.topCenter,
                                      heightFactor: math.max(0.0, v),
                                      child: ExcludeSemantics(
                                        excluding: widget.branch != e,
                                        child: Opacity(
                                          opacity: v.clamp(0.0, 1.0),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.stretch,
                                            children: [for (final sub in e.entries) _entry(context, sub, child: true)],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                          ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _entry(BuildContext context, MenuEntry<T> e, {bool child = false}) => switch (e) {
    MenuDivider<T>() => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Divider(height: 1, thickness: 1, color: context.colors.divider),
    ),
    MenuSection<T>(:final title) => Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 4),
      child: Text(title, style: context.text.labelSmall?.copyWith(fontWeight: FontWeight.w600)),
    ),
    _ => _row(context, e, child: child),
  };

  Widget _row(BuildContext context, MenuEntry<T> e, {required bool child}) {
    final item = e is MenuItem<T> ? e : null;
    final branch = e is MenuBranch<T> ? e : null;
    final expanded = branch != null && branch == widget.branch;
    final enabled = _enabled(e);
    final label = item?.label ?? branch!.label;
    final icon = item?.icon ?? branch?.icon;
    final color = !enabled
        ? context.scheme.onSurface.withValues(alpha: .38)
        : item?.destructive == true
        ? context.scheme.error
        : context.scheme.onSurface;
    return Semantics(
      key: _rows.putIfAbsent(e, GlobalKey.new),
      button: true,
      enabled: enabled,
      expanded: branch == null ? null : expanded,
      label: label,
      hint: item?.subtitle,
      selected: item?.checked == true ? true : null,
      excludeSemantics: true,
      onTap: enabled ? () => _activate(e) : null,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: Container(
          constraints: BoxConstraints(minHeight: widget.itemHeight),
          margin: const EdgeInsets.symmetric(horizontal: 6),
          padding: EdgeInsets.fromLTRB(child ? 27 : 12, 6, 12, 6),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: child ? 17 : 19, color: item?.iconColor ?? color),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.text.bodyMedium?.copyWith(
                        color: color,
                        fontWeight: expanded ? FontWeight.w600 : null,
                      ),
                    ),
                    if (item?.subtitle != null)
                      Text(
                        item!.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.text.labelSmall,
                      ),
                  ],
                ),
              ),
              if (item?.shortcut != null && MediaQuery.sizeOf(context).width >= 480)
                Text(item!.shortcut!, style: context.text.labelSmall),
              if (item?.checked == true) Icon(Icons.check_rounded, size: 17, color: context.scheme.primary),
              if (branch != null)
                AnimatedRotation(
                  turns: expanded ? .25 : 0,
                  duration: Motion.reduced(context) ? Duration.zero : Motion.short,
                  child: Icon(Icons.chevron_right_rounded, size: 18, color: context.scheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Alerts and glass dialogs
// ---------------------------------------------------------------------------

class AlertAction<T> {
  const AlertAction(this.label, this.value, {this.preferred = false, this.destructive = false});

  final String label;
  final T value;
  final bool preferred;
  final bool destructive;
}

/// iOS-style alert on thick glass with capsule buttons.
Future<T?> showAppAlert<T>({
  required BuildContext context,
  required String title,
  String? message,
  Widget? content,
  required List<AlertAction<T>> actions,
  IconData? icon,
}) {
  return showGlassDialog<T>(
    context: context,
    maxWidth: 340,
    builder: (context) {
      final scheme = context.scheme;
      return Padding(
        padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 30, color: scheme.primary),
              const SizedBox(height: 10),
            ],
            Text(title, textAlign: TextAlign.center, style: context.text.titleMedium),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(message, textAlign: TextAlign.center, style: context.text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
            ],
            if (content != null) ...[const SizedBox(height: 14), content],
            const SizedBox(height: 18),
            if (actions.length == 2)
              Row(
                children: [
                  for (var i = 0; i < 2; i++) ...[
                    if (i == 1) const SizedBox(width: 10),
                    Expanded(child: _AlertButton<T>(action: actions[i])),
                  ],
                ],
              )
            else
              for (var i = 0; i < actions.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                _AlertButton<T>(action: actions[i]),
              ],
          ],
        ),
      );
    },
  );
}

class _AlertButton<T> extends StatelessWidget {
  const _AlertButton({required this.action});

  final AlertAction<T> action;

  @override
  Widget build(BuildContext context) {
    final style = action.preferred
        ? (action.destructive ? PillStyle.destructive : PillStyle.filled)
        : PillStyle.tonal;
    Widget button = PillButton(
      label: action.label,
      style: style,
      expand: true,
      height: context.isDesktop ? 40 : 48,
      onPressed: () => Navigator.of(context).pop(action.value),
    );
    if (action.destructive && !action.preferred) {
      button = DefaultTextStyle.merge(style: TextStyle(color: context.colors.destructive), child: button);
    }
    return button;
  }
}

/// A modal panel on thick glass that pops in on a spring.
Offset? _routeAnchor(BuildContext context) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return null;
  final media = MediaQuery.maybeOf(context);
  if (media != null && box.size == media.size && box.localToGlobal(Offset.zero) == Offset.zero) {
    return FoldPanes.from(media).primary.center;
  }
  return box.localToGlobal(box.size.center(Offset.zero));
}

Future<T?> showGlassDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  double maxWidth = 460,
  bool dismissible = true,
}) {
  return Navigator.of(context, rootNavigator: true).push<T>(
    _GlassDialogRoute<T>(
      builder: builder,
      maxWidth: maxWidth,
      anchor: _routeAnchor(context),
      dismissible: dismissible,
      capturedTheme: Theme.of(context),
      glass: GlassTheme.of(context),
    ),
  );
}

class _GlassDialogRoute<T> extends PopupRoute<T> {
  _GlassDialogRoute({
    required this.builder,
    required this.maxWidth,
    required this.anchor,
    required this.dismissible,
    required this.capturedTheme,
    required this.glass,
  });

  final WidgetBuilder builder;
  final double maxWidth;
  final Offset? anchor;
  final bool dismissible;
  final ThemeData capturedTheme;
  final GlassThemeData glass;

  @override
  Color? get barrierColor => Colors.black.withValues(alpha: capturedTheme.brightness == Brightness.dark ? 0.42 : 0.22);

  @override
  bool get barrierDismissible => dismissible;

  @override
  String? get barrierLabel => '关闭';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 420);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 200);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    return FoldOverlay(anchor:anchor,builder:(context,_)=>_page(context,animation));
  }

  Widget _page(BuildContext context,Animation<double> animation) {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return Theme(
      data: capturedTheme,
      child: GlassTheme(
        data: glass,
        child: AnimatedBuilder(
          animation: animation,
          builder: (context, child) {
            final forward = animation.status != AnimationStatus.reverse;
            final t = forward ? Motion.spatialCurve.transform(animation.value) : Curves.easeIn.transform(animation.value);
            final o = forward ? Curves.easeOut.transform((animation.value * 2.2).clamp(0.0, 1.0)) : animation.value;
            return Opacity(
              opacity: o.clamp(0.0, 1.0),
              child: Transform.scale(scale: forward ? 1.12 - 0.12 * t : 0.96 + 0.04 * t, child: child),
            );
          },
          child: SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + inset),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: LiquidGlass(
                    borderRadius: Corners.alert,
                    variant: GlassVariant.thick,
                    shadow: GlassShadow.menu,
                    child: Material(type: MaterialType.transparency, child: Builder(builder: builder)),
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
// Bottom sheets with detents
// ---------------------------------------------------------------------------

/// A sheet that snaps between [detents] (fractions of the screen) and is
/// dragged away to dismiss. On desktop it opens as a centred panel instead.
Future<T?> showAppSheet<T>({
  required BuildContext context,
  required Widget Function(BuildContext context, ScrollController controller) builder,
  String? title,
  List<double> detents = const [0.55, 0.93],
  double? initial,
  List<Widget> actions = const [],
}) {
  if (context.isDesktop && !context.isCompact) {
    return showGlassDialog<T>(
      context: context,
      maxWidth: 560,
      builder: (context) {
        final controller = ScrollController();
        return SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.72,
          child: Column(
            children: [
              _SheetHeader(title: title, actions: actions),
              Expanded(child: builder(context, controller)),
            ],
          ),
        );
      },
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    anchorPoint:_routeAnchor(context),
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.25),
    builder: (context) {
      return DraggableScrollableSheet(
        expand: false,
        snap: true,
        initialChildSize: initial ?? detents.first,
        minChildSize: math.min(0.25, detents.first),
        maxChildSize: detents.last,
        snapSizes: detents,
        snapAnimationDuration: const Duration(milliseconds: 320),
        builder: (context, controller) {
          final colors = context.colors;
          return DecoratedBox(
            decoration: ShapeDecoration(
              color: colors.isDark ? colors.card : colors.page,
              shape: const RoundedSuperellipseBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(Corners.alert)),
              ),
            ),
            child: Column(
              children: [
                const SizedBox(height: 8),
                Container(
                  width: 38,
                  height: 5,
                  decoration: ShapeDecoration(
                    color: context.scheme.onSurfaceVariant.withValues(alpha: 0.35),
                    shape: const StadiumBorder(),
                  ),
                ),
                _SheetHeader(title: title, actions: actions),
                Expanded(child: builder(context, controller)),
              ],
            ),
          );
        },
      );
    },
  );
}

class _SheetHeader extends StatelessWidget {
  const _SheetHeader({this.title, this.actions = const []});

  final String? title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    if (title == null && actions.isEmpty) return const SizedBox(height: 8);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 12, 6),
      child: Row(
        children: [
          Expanded(child: Text(title ?? '', style: context.text.titleLarge?.copyWith(fontWeight: FontWeight.w700))),
          ...actions,
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Toasts (glass banners)
// ---------------------------------------------------------------------------

enum ToastKind { info, success, warning, error }

abstract final class AppToast {
  static OverlayEntry? _current;
  static GlobalKey<_ToastState>? _currentKey;

  static void show(
    BuildContext context,
    String message, {
    ToastKind kind = ToastKind.info,
    IconData? icon,
    String? actionLabel,
    VoidCallback? onAction,
    Duration duration = const Duration(milliseconds: 3200),
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _currentKey?.currentState?.dismiss();
    final key = GlobalKey<_ToastState>();
    final origin = _routeAnchor(context);
    final theme = Theme.of(context);
    final glass = GlassTheme.of(context);
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => FoldOverlay(
        anchor: origin,
        builder: (context, _) => Stack(
          children: [
            _Toast(
              key: key,
              message: message,
              kind: kind,
              icon: icon,
              actionLabel: actionLabel,
              onAction: onAction,
              duration: duration,
              theme: theme,
              glass: glass,
              onDone: () {
                entry.remove();
                if (identical(_current, entry)) {
                  _current = null;
                  _currentKey = null;
                }
              },
            ),
          ],
        ),
      ),
    );
    _current = entry;
    _currentKey = key;
    overlay.insert(entry);
  }
}

class _Toast extends StatefulWidget {
  const _Toast({
    super.key,
    required this.message,
    required this.kind,
    required this.duration,
    required this.theme,
    required this.glass,
    required this.onDone,
    this.icon,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final ToastKind kind;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Duration duration;
  final ThemeData theme;
  final GlassThemeData glass;
  final VoidCallback onDone;

  @override
  State<_Toast> createState() => _ToastState();
}

class _ToastState extends State<_Toast> with SingleTickerProviderStateMixin {
  late final SpringAnimator _t = SpringAnimator(vsync: this, value: 0);
  Timer? _timer;
  bool _leaving = false;
  double _drag = 0;

  @override
  void initState() {
    super.initState();
    _t.animateTo(1, spring: Motion.liquid);
    _timer = Timer(widget.duration, dismiss);
  }

  void dismiss() {
    if (_leaving) return;
    _leaving = true;
    _timer?.cancel();
    _t.animateTo(0, spring: Motion.fade).then((_) {
      if (mounted) widget.onDone();
    });
    // Safety in case the ticker is muted.
    Future<void>.delayed(const Duration(milliseconds: 700), () {
      if (mounted && _leaving) widget.onDone();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final scheme = theme.colorScheme;
    final colors = theme.extension<LuminaColors>() ?? LuminaColors.from(scheme);
    final (icon, accent) = switch (widget.kind) {
      ToastKind.info => (widget.icon ?? Icons.info_rounded, scheme.primary),
      ToastKind.success => (widget.icon ?? Icons.check_circle_rounded, colors.success),
      ToastKind.warning => (widget.icon ?? Icons.warning_amber_rounded, colors.warning),
      ToastKind.error => (widget.icon ?? Icons.error_rounded, scheme.error),
    };
    final top = MediaQuery.paddingOf(context).top + 12;
    return Theme(
      data: theme,
      child: GlassTheme(
        data: widget.glass,
        child: AnimatedBuilder(
          animation: _t.animation,
          builder: (context, child) {
            final v = _t.value;
            // The drop stretches along its fall, squashes as it lands, and
            // stretches towards a finger tugging it down.
            final fall = _leaving ? 0.0 : _t.velocity * 90;
            final stretch = rubberBand(fall * 0.012, 7) + (_drag > 0 ? rubberBand(_drag, 14) : 0);
            return Align(
              alignment: Alignment.topCenter,
              child: Transform.translate(
                offset: Offset(0, top - (1 - v) * 90 + math.min(0, _drag)),
                child: IgnorePointer(
                  ignoring: _leaving,
                  child: Opacity(
                    opacity: v.clamp(0.0, 1.0),
                    child: Transform.scale(
                      scale: 0.9 + 0.1 * v,
                      child: PressScope(data: PressPull(pull: Offset(0, stretch)), child: child!),
                    ),
                  ),
                ),
              ),
            );
          },
          child: Center(
            heightFactor: 1,
            child: GestureDetector(
              onVerticalDragUpdate: (d) => setState(() => _drag += d.delta.dy),
              onVerticalDragEnd: (d) {
                if (_drag < -24 || (d.primaryVelocity ?? 0) < -300) {
                  dismiss();
                } else {
                  setState(() => _drag = 0);
                  // Let go of a tug: bounce back like a released drop.
                  _t.animateTo(1, spring: Motion.liquid, velocity: _drag > 0 ? -2.5 : 0);
                }
              },
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520, minWidth: 200),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: LiquidGlass(
                    borderRadius: 26,
                    variant: GlassVariant.thick,
                    shadow: GlassShadow.menu,
                    child: Material(
                      type: MaterialType.transparency,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 11, 10, 11),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icon, color: accent, size: 22),
                            const SizedBox(width: 10),
                            Flexible(
                              child: Text(
                                widget.message,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
                              ),
                            ),
                            if (widget.actionLabel != null) ...[
                              const SizedBox(width: 8),
                              PillButton(
                                label: widget.actionLabel!,
                                compact: true,
                                style: PillStyle.tonal,
                                onPressed: () {
                                  widget.onAction?.call();
                                  dismiss();
                                },
                              ),
                            ] else
                              const SizedBox(width: 6),
                          ],
                        ),
                      ),
                    ),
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
