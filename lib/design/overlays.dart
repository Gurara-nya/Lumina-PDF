import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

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

/// Opens a glass menu for [anchor].
///
/// A control wrapped in a [MenuSource] turns into its menu, as in FlClash:
/// the control hides, a drop of glass shaped like it (carrying its glyph)
/// melts into a platter that swells out of its centre over its place, and on
/// closing the platter flows back into the drop, which becomes the control
/// again. Any other anchor (a card, a row, a point) opens the menu beside it,
/// growing from the nearest point.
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
  final source = MenuSource.maybeOf(context);
  final sourceRect = source?.globalRect;
  final morph =
      source != null &&
      sourceRect != null &&
      !anchor.isEmpty &&
      anchor.shortestSide <= 72 &&
      anchor.longestSide <= 220 &&
      sourceRect.inflate(6).contains(anchor.center);
  final menu = _MenuSpec<T>(
    anchor,
    anchorRadius,
    tracks ? candidate : null,
    entries,
    width,
    Theme.of(context),
    GlassTheme.of(context),
    Motion.reduced(context),
    morph ? source.begin(anchor: tracks ? candidate : null) : null,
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
    this.origin,
  );
  final Rect anchor;
  final double? anchorRadius;
  final Rect? Function()? returnAnchor;
  final List<MenuEntry<T>> entries;
  final double width;
  final ThemeData theme;
  final GlassThemeData glass;
  final bool reduced;

  /// The control this menu turns out of, when it does.
  final MenuOrigin? origin;
  bool get morph => origin != null;
  Duration get opening => reduced ? Duration.zero : _openDuration;
  Duration get closing => reduced ? Duration.zero : _closeDuration;
}

/// The opening springs settle within this time; the menu takes input from
/// its first frame.
const _openDuration = Duration(milliseconds: 450);

/// Closing always takes this long, even from a half-open menu.
const _closeDuration = Duration(milliseconds: 500);

/// A reversing controller shortens the way back in proportion to how far it
/// had opened. Stretches it so the return always takes its full time.
void _fullReturn(AnimationController controller, Duration closing) {
  if (controller.value > 0 && closing > Duration.zero) {
    controller.reverseDuration = closing * (1 / math.max(controller.value, 1e-3));
  }
}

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
  bool didPop(T? result) {
    final c = controller;
    if (c != null) _fullReturn(c, menu.closing);
    return super.didPop(result);
  }

  @override
  void dispose() {
    menu.origin?.end();
    super.dispose();
  }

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
  var handedOff = false;
  void remove() {
    drag.detach();
    history?.remove();
    history = null;
    entry.remove();
    entry.dispose();
    motion.dispose();
    // A menu handed to a route keeps its control hidden until that route goes.
    if (!handedOff) menu.origin?.end();
  }

  void finish(T? value) {
    if (closing) return;
    closing = true;
    drag.detach();
    result.complete(value);
    _fullReturn(motion, menu.closing);
    motion.reverse().whenCompleteOrCancel(remove);
  }

  void keep() {
    if (closing) return;
    closing = true;
    final route = _GlassMenuRoute(menu, start: motion.value, branch: key.currentState?._branch);
    handedOff = navigator.mounted && (owner == null || owner.isCurrent);
    remove();
    result.complete(handedOff ? navigator.push<T>(route) : null);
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

/// The growing glass of a menu (global coordinates): its centre, its size as
/// a share of the finished menu, how far its height has gone from square to
/// the menu's, and how round its corners still are (1 = fully round).
class _Platter {
  const _Platter(this.center, this.scale, this.aspect, this.round);
  final Offset center;
  final double scale, aspect, round;

  static const radius = 22.0;

  _Platter shift(Offset by) => _Platter(center + by, scale, aspect, round);

  Rect rect(Size card) => Rect.fromCenter(
    center: center,
    width: card.width * math.max(0.0, scale),
    height: math.max(0.0, card.width + (card.height - card.width) * aspect) * math.max(0.0, scale),
  );

  /// Starts as a circle, and squares off to the menu's corners.
  double cornerRadius(Size card) {
    final r = rect(card);
    final corners = (radius + card.width * .48 * round) * math.max(0.0, scale);
    return math.max(0.0, math.min(r.shortestSide / 2, math.max(corners, radius * .7 * math.min(1.0, scale))));
  }
}

/// The trigger's drop: where it is and its size as a share of the trigger.
typedef _Drop = ({Offset center, double share});

class _MenuSurfaceState<T> extends State<_MenuSurface<T>> with SingleTickerProviderStateMixin {
  final _body = GlobalKey<_MenuBodyState<T>>();
  late MenuBranch<T>? _branch = widget.initialBranch;
  LocalHistoryEntry? _branchHistory;

  /// The glass as last drawn (global), with and without touch deformation.
  Rect? _lastRect, _restRect;

  /// The last frame's motion state (global), from which closing starts.
  _Platter? _lastPlatter, _closeFrom;
  _Drop? _lastDrop, _dropFrom;
  double _lastContent = 0, _contentFrom = 1;
  double? _closeRaw;

  // A finger on the menu: the glass swells, lights up under the finger, and
  // stretches towards a finger dragged past its edge, settling back with a
  // wobble on release (the same feel as glass buttons).
  late final LiquidMotion _touch = LiquidMotion(vsync: this);
  late final SpringValue _swell = _touch.spring(0, spec: LiquidSprings.press);
  late final SpringValue _pullX = _touch.spring(0, spec: LiquidSprings.follow, epsilon: .01);
  late final SpringValue _pullY = _touch.spring(0, spec: LiquidSprings.follow, epsilon: .01);
  late final SpringValue _glow = _touch.spring(0, spec: LiquidSprings.glowIn);
  late final Listenable _motion = Listenable.merge([widget.animation, _touch]);
  static final _release = SpringSpec.duration(420, bounce: .34);
  Offset? _finger;
  bool _pressed = false, _engaged = false;

  // Motion (after FlClash's popup): the platter grows from a seed at the
  // trigger's centre on a spring that overshoots, so the glass swells past
  // its size and settles. Its height starts square and stretches to the
  // menu's, its corners start round and square off a moment later on their
  // own spring, and its centre is thrown a little past its path and falls
  // back. The trigger's drop shrinks into the platter on a softer spring,
  // the two joined by a liquid neck.
  static SpringSimulation _unit(double stiffness, double ratio) =>
      SpringSimulation(SpringDescription.withDampingRatio(mass: 1, stiffness: stiffness, ratio: ratio), 0, 1, 0);
  static final _grow = _unit(400, .7);
  static final _square = _unit(324, .66);
  static final _drop = _unit(165, .8);
  static double get _openSeconds => _openDuration.inMicroseconds / 1e6;
  static double get _closeSeconds => _closeDuration.inMicroseconds / 1e6;

  /// The platter starts at this share of the trigger; the drop shrinks to that.
  static const _seedShare = .41, _dropShare = .25;

  /// How far apart the drop and the platter still melt together (px).
  static const _neck = 28.0;

  /// A pulse that rises from 0 to 1 at [peak] seconds and falls away again.
  static double _pulse(double t, double peak, double sharpness) {
    if (t <= 0) return 0;
    final x = t / peak;
    return (math.pow(x, sharpness) * math.exp(sharpness * (1 - x))).toDouble();
  }

  /// A spring's progress at [t], scaled to arrive exactly at [end].
  static double _arrive(SpringSimulation s, double t, double end) => s.x(t) / s.x(end);

  double _seedSize(Rect anchor) => widget.menu.morph ? anchor.shortestSide * _seedShare : 22;

  /// Where a menu opened beside [anchor] grows from: the anchor's point
  /// nearest the menu.
  static Offset _seed(Rect anchor, Rect card) =>
      Offset(card.center.dx.clamp(anchor.left, anchor.right), card.center.dy.clamp(anchor.top, anchor.bottom));

  _Platter _opening(double t, Rect card, Offset from, double seed) {
    final p = _grow.x(t);
    final s0 = (seed / card.width).clamp(.01, 1.0);
    final dy = card.center.dy - from.dy;
    final dist = (card.center - from).distance;
    final throw_ = dy.sign * (math.min(1.0, dist / 30) * 23 + .124 * dist) * _pulse(t, .098, 3.3);
    final round = t < .07 ? 1.0 : 1 - _square.x(t - .07);
    return _Platter(Offset.lerp(from, card.center, p)! + Offset(0, throw_), s0 + (1 - s0) * p, p, round);
  }

  _Platter _closing(double t, _Platter from, Offset to, Rect card, double seed) {
    final q = _arrive(_grow, t, _closeSeconds);
    final s0 = (seed / card.width).clamp(.01, 1.0);
    final dy = to.dy - from.center.dy;
    final dist = (to - from.center).distance;
    // Gathers itself (a small push away), then is pulled in a little past
    // its place, where the control's drop is regrowing.
    final bob = dy.sign * (-math.min(.15 * dist, 14) * _pulse(t, .072, 2.4) + math.min(.12 * dist, 10) * _pulse(t, .176, 4.9));
    return _Platter(
      Offset.lerp(from.center, to, q)! + Offset(0, bob),
      from.scale + (s0 - from.scale) * q,
      from.aspect * (1 - q),
      from.round + (1 - from.round) * q,
    );
  }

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
      _closeFrom = _lastPlatter;
      _dropFrom = _lastDrop;
      _contentFrom = _lastContent;
    } else if (status == AnimationStatus.forward) {
      _closeRaw = null;
      _closeFrom = null;
    } else if (status == AnimationStatus.dismissed) {
      // The drop is the control again: show the real one in its place.
      widget.menu.origin?.end();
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
      // A held menu opens under a finger still on its trigger: the glass only
      // follows once the finger has been on it.
      if (rest.contains(global)) _engaged = true;
      final dx = global.dx < rest.left ? global.dx - rest.left : (global.dx > rest.right ? global.dx - rest.right : 0.0);
      final dy = global.dy < rest.top ? global.dy - rest.top : (global.dy > rest.bottom ? global.dy - rest.bottom : 0.0);
      final limit = math.min(60.0, rest.shortestSide * 7 / 32);
      _swell.animateTo(_engaged ? 1 : 0, LiquidSprings.press);
      _pullX.animateTo(_engaged ? rubberBand(dx, limit) : 0, LiquidSprings.follow);
      _pullY.animateTo(_engaged ? rubberBand(dy, limit) : 0, LiquidSprings.follow);
    }
    _touch.kick();
  }

  @override
  Widget build(BuildContext context) {
    final menu = widget.menu;
    final page = FoldOverlay(
      anchor: menu.returnAnchor?.call()?.center ?? menu.anchor.center,
      builder: (context, region) => _page(context, widget.animation, menu.anchor.shift(-region.topLeft), region.topLeft),
    );
    final origin = menu.origin;
    // A control turning into its menu hides once its glyph is captured; the
    // menu draws from that frame on, so the two never show at once.
    if (origin == null) return page;
    return ValueListenableBuilder<bool>(
      valueListenable: origin.ready,
      builder: (context, ready, child) => ready ? child! : const SizedBox.shrink(),
      child: page,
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
    final minLeft = pad.left + 12.0, maxLeft = math.max(minLeft, screen.width - pad.right - w - 12);
    final minTop = pad.top + 12.0;
    final alignRight = anchor.center.dx > screen.width / 2;
    final left = (alignRight ? anchor.right - w : anchor.left).clamp(minLeft, maxLeft).toDouble();
    // Opening a submenu grows the glass on the same bouncy spring as the rows.
    return SpringBuilder(
      value: targetHeight,
      spring: _MenuBodyState.branchSpring,
      builder: (context, height, child) {
        final maxTop = math.max(minTop, screen.height - bottomInset - height - 12);
        late final double top;
        if (menu.morph) {
          // Over the control, its top just above the control's top (or, where
          // the menu does not fit below, its bottom just below the control's).
          final fitsBelow = anchor.top - 8 + rootHeight <= screen.height - bottomInset - 12;
          top = (fitsBelow ? anchor.top - 8 : anchor.bottom + 8 - height).clamp(minTop, maxTop).toDouble();
        } else {
          final belowSpace = screen.height - bottomInset - 20 - anchor.bottom;
          final aboveSpace = anchor.top - pad.top - 20;
          final below = belowSpace >= rootHeight || (aboveSpace < rootHeight && belowSpace >= aboveSpace);
          top = (below ? anchor.bottom + 8 : anchor.top - 8 - height).clamp(minTop, maxTop).toDouble();
        }
        final card = Rect.fromLTWH(left, top, w, height);
        return Theme(
          data: capturedTheme,
          child: GlassTheme(
            data: menu.glass,
            child: AnimatedBuilder(
              animation: _motion,
              builder: (context, child) => _frame(context, child!, animation.value, anchor, card, paneOrigin, dark),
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

  Widget _frame(BuildContext context, Widget body, double raw, Rect anchor, Rect card, Offset paneOrigin, bool dark) {
    final menu = widget.menu;
    final morph = menu.morph;
    // The control as it is now (it keeps settling from its press while hidden).
    final live = menu.returnAnchor?.call()?.shift(-paneOrigin) ?? anchor;
    final closeRaw = _closeRaw, closeFrom = _closeFrom;
    final closing = widget.animation.status == AnimationStatus.reverse && closeRaw != null && closeFrom != null;
    late final _Platter platter;
    Rect? drop;
    late final double content, contentBlur, glyph, glyphBlur, surface, shadow;
    if (closing) {
      // How far the closing has run, whatever its duration.
      final u = closeRaw <= 0 ? 1.0 : (1 - widget.animation.value / closeRaw).clamp(0.0, 1.0);
      final t = u * _closeSeconds;
      final to = morph ? live.center : _seed(live, card);
      platter = _closing(t, closeFrom.shift(-paneOrigin), to, card, _seedSize(live));
      if (morph) {
        // The control's drop regrows in its own place (inside the menu, which
        // covers it) and the platter flows back into it; a drop caught on its
        // way out returns there first.
        final from = _dropFrom;
        final start = from == null ? live.center : from.center - paneOrigin;
        final share0 = from?.share ?? _dropShare;
        final d = _arrive(_drop, t, _closeSeconds);
        final home = _arrive(_grow, t, _closeSeconds).clamp(0.0, 1.0);
        final share = share0 + (1 - share0) * d;
        drop = Rect.fromCenter(center: Offset.lerp(start, live.center, home)!, width: live.width * share, height: live.height * share);
      }
      content = _contentFrom * (1 - Curves.easeOut.transform((t / .1).clamp(0.0, 1.0)));
      contentBlur = 4 * (1 - content);
      glyph = .2 + .8 * Curves.ease.transform((t / .47).clamp(0.0, 1.0));
      glyphBlur = 4 * (1 - glyph);
      surface = morph ? 1 : ((1 - u) / .3).clamp(0.0, 1.0);
      shadow = 1 - _arrive(_grow, t, _closeSeconds).clamp(0.0, 1.0);
    } else {
      final t = raw * _openSeconds;
      // Once open, exactly in place (the springs' last fractions of a pixel
      // would otherwise remain).
      final open = raw >= 1;
      final from = morph ? live.center : _seed(live, card);
      platter = open ? _Platter(card.center, 1, 1, 0) : _opening(t, card, from, _seedSize(live));
      if (morph && !open) {
        final d = _drop.x(t);
        final share = 1 - (1 - _dropShare) * d;
        drop = Rect.fromCenter(center: Offset.lerp(live.center, card.center, d)!, width: live.width * share, height: live.height * share);
      }
      final settled = open ? 1.0 : _grow.x(t).clamp(0.0, 1.0);
      content = settled;
      contentBlur = open ? 0 : math.sqrt(math.pow(4 * (1 - settled), 2) + math.pow(1.9 * _pulse(t, .069, 2.1), 2));
      final gone = (settled / .25).clamp(0.0, 1.0);
      glyph = 1 - gone;
      glyphBlur = 4 * gone;
      surface = morph || open ? 1 : (t / .04).clamp(0.0, 1.0);
      shadow = settled;
    }
    _lastPlatter = platter.shift(paneOrigin);
    _lastDrop = drop == null ? null : (center: drop.center + paneOrigin, share: drop.width / math.max(1.0, live.width));
    _lastContent = content;

    final rest = platter.rect(card.size);
    _restRect = rest.shift(paneOrigin);
    // Touch deformation on top of the motion.
    final swell = _swell.value.clamp(0.0, 1.3);
    final grow = 1 + .035 * swell;
    final pull = Offset(_pullX.value, _pullY.value);
    final drawn = stretchRect(Rect.fromCenter(center: rest.center, width: rest.width * grow, height: rest.height * grow), pull);
    final radius = platter.cornerRadius(card.size) * grow;
    _lastRect = drawn.shift(paneOrigin);

    // The drop melts into the platter until it is deep inside it.
    final pills = [GlassPill(drawn, radius)];
    final blends = <double>[0];
    final inner = drawn.deflate(_neck);
    if (drop != null && !(inner.contains(drop.topLeft) && inner.contains(drop.bottomRight))) {
      final r = math.min(drop.shortestSide / 2, (menu.anchorRadius ?? double.infinity) * (drop.width / math.max(1.0, live.width)));
      pills.add(GlassPill(drop, r));
      blends.add(_neck);
    }
    final shape = drop == null ? drawn : drawn.expandToInclude(drop);
    final box = shape.inflate(32);
    final finger = _finger;
    final contentScale = drawn.width / card.width;
    Widget glyphLayer = const SizedBox.shrink();
    final origin = menu.origin;
    final image = origin?.glyph, g = origin?.glyphRect, a = origin?.anchorRect;
    if (image != null && g != null && a != null && drop != null && glyph > .01 && a.width > 0 && a.height > 0) {
      // The glyph rides in the drop, placed as it sat in the control.
      final kx = drop.width / a.width, ky = drop.height / a.height;
      final at = Rect.fromLTWH(drop.left + (g.left - a.left) * kx, drop.top + (g.top - a.top) * ky, g.width * kx, g.height * ky);
      Widget picture = RawImage(image: image, fit: BoxFit.fill);
      if (glyphBlur > .1) picture = ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: glyphBlur, sigmaY: glyphBlur), child: picture);
      glyphLayer = Positioned.fromRect(rect: at, child: IgnorePointer(child: Opacity(opacity: glyph.clamp(0.0, 1.0), child: picture)));
    }
    Widget inside = Opacity(opacity: content.clamp(0.0, 1.0), child: body);
    if (contentBlur > .1) {
      inside = ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: contentBlur, sigmaY: contentBlur), child: inside);
    }
    return Stack(
      children: [
        Positioned.fromRect(
          key: const ValueKey('menu glass'),
          rect: box,
          child: IgnorePointer(
            child: Opacity(
              opacity: surface,
              child: GooGlass(
                key: const ValueKey('menu morph surface'),
                shape: GooShape([for (final p in pills) p.shift(-box.topLeft)], blends: blends),
                captureBounds: card.expandToInclude(anchor).expandToInclude(live).inflate(48).shift(-box.topLeft),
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
          key: const ValueKey('menu rows'),
          rect: drawn,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: OverflowBox(
              minWidth: card.width,
              maxWidth: card.width,
              minHeight: card.height,
              maxHeight: card.height,
              child: Transform.translate(
                offset: pull * .3,
                child: Transform.scale(scale: contentScale, child: inside),
              ),
            ),
          ),
        ),
        KeyedSubtree(key: const ValueKey('menu glyph'), child: glyphLayer),
      ],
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
  late final LiquidMotion _motion = LiquidMotion(vsync: this);

  /// The row highlight: its top and bottom edges (pixels) and strength.
  late final _glide = GlidingHighlight(_motion);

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

  /// Running while the pointer crosses a gap between rows.
  Timer? _dwell, _edgeScroll, _gap;
  Offset? _branchPoint, _lastPoint;
  int? _pointer;
  double _scrollStart = 0;

  @override
  void dispose() {
    _dwell?.cancel();
    _edgeScroll?.cancel();
    _gap?.cancel();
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
    _gap?.cancel();
    _gap = null;
    if (e == _active && _glide.alpha.target == (e == null ? 0 : strength)) return;
    final rect = e == null ? null : _rowRect(e);
    final stack = _stack.currentContext?.findRenderObject() as RenderBox?;
    if (e == null) {
      _glide.leave();
    } else if (rect != null && stack != null) {
      if (_active != e && (widget.held || _pointer != null)) lightHaptic();
      // From whichever row it shows on, even across a divider or a title.
      final top = stack.globalToLocal(rect.topLeft).dy;
      _glide.moveTo(top, top + rect.height, strength: strength);
    } else {
      _glide.alpha.animateTo(strength, LiquidSprings.hover);
    }
    _active = e;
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
    if (hit != _active || hit == null) _dwell?.cancel();
    if (hit == null && _active != null && widget.visibleRect()?.contains(p) == true) {
      // Over a divider, a section title or a disabled row: the highlight
      // waits on the last row a moment, so crossing the gap carries it on
      // to the next row instead of fading out and popping up again.
      _gap ??= Timer(const Duration(milliseconds: 160), () {
        _gap = null;
        if (mounted) _light(null);
      });
    } else {
      _light(hit, strength: hover ? .65 : 1);
      if (hit is MenuBranch<T> && hit != widget.branch && _dwell?.isActive != true) {
        _dwell = Timer(const Duration(milliseconds: 190), () {
          final point = _lastPoint;
          if (mounted && point != null && _active == hit && _hit(point) == hit) _expand(hit, point);
        });
      }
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
            // Off the menu's edge: as over a gap between rows, the highlight
            // waits a moment, so grazing the edge does not make it flicker.
            if (_pointer == null && !widget.held) {
              _dwell?.cancel();
              _lastPoint = null;
              _gap ??= Timer(const Duration(milliseconds: 160), () {
                _gap = null;
                if (!mounted) return;
                _light(null);
                widget.onFinger(null);
              });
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
                      final a = _glide.alpha.value.clamp(0.0, 1.0);
                      if (a <= .002) return const SizedBox.shrink();
                      final up = _lift.value.clamp(0.0, 1.2);
                      final lifted = up.clamp(0.0, 1.0);
                      final gx = 3.0 * up, gy = 1.5 * up;
                      final dark = Theme.of(context).brightness == Brightness.dark;
                      return Positioned(
                        left: 6 - gx,
                        right: 6 - gx,
                        top: _glide.start.value - gy,
                        height: math.max(0.0, _glide.end.value - _glide.start.value) + 2 * gy,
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
