import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/colors.dart';
import '../../design/controls.dart';
import '../../design/glass.dart';
import '../../design/motion.dart';
import '../../design/overlays.dart';
import '../../design/shapes.dart';
import '../../models/translation.dart';
import '../../state/translation_controller.dart';
import '../translation_settings.dart';

/// How far into an edge a dragged window has to go to dock there.
const double _dockZone = 44;

/// Room the text selection's toolbar takes above (or below) the selection.
const double _toolbarClearance = 64;

/// The translation window over a reader.
///
/// It comes in three manners:
/// * following the selection (not pinned): it opens beside the selected text
///   and leaves with the selection;
/// * pinned: it stays where it was put, and keeps translating whatever is
///   selected next; dragging the window pins it;
/// * docked to a side of the reader (or its bottom on phones), the page
///   making room for it. Drag a window into an edge to dock it, and its
///   header out again to float it.
class TranslationOverlay extends StatefulWidget {
  const TranslationOverlay({
    super.key,
    required this.controller,
    required this.area,
    required this.dockBounds,
    required this.compact,
    required this.onSetup,
    this.anchor,
    this.anchorKey,
    this.anchorChanges,
    this.onCopied,
  });

  final TranslationController controller;

  /// Where a floating window may go, in this widget's coordinates.
  final Rect area;

  /// Where a docked window goes.
  final Rect dockBounds;

  /// Phones dock at the bottom; wider windows at either side.
  final bool compact;
  final VoidCallback onSetup;

  /// The selection, in this widget's coordinates, for a following window.
  final Rect? Function()? anchor;

  /// Fires when [anchor] may have moved (the page scrolled or zoomed).
  final Listenable? anchorChanges;

  /// Stays the same while the same text is selected (its place on the
  /// page): the window then moves with the page at once. A new selection
  /// has a new key, and the window glides over to it.
  final Object? anchorKey;
  final ValueChanged<String>? onCopied;

  /// [dock] as it can be shown: the bottom on phones, the sides on wider
  /// windows; otherwise the window floats.
  static TranslationDock effectiveDock(TranslationDock dock, {required bool compact}) {
    if (dock == TranslationDock.bottom && !compact) return TranslationDock.floating;
    if (dock.side && compact) return TranslationDock.floating;
    return dock;
  }

  /// The rectangle a dock takes inside [bounds].
  static Rect dockRect(TranslationDock dock, Rect bounds, double extent) {
    final e = clampDockExtent(dock, bounds, extent);
    return switch (dock) {
      TranslationDock.left => Rect.fromLTWH(bounds.left, bounds.top, e, bounds.height),
      TranslationDock.right => Rect.fromLTWH(bounds.right - e, bounds.top, e, bounds.height),
      TranslationDock.bottom => Rect.fromLTWH(bounds.left, bounds.bottom - e, bounds.width, e),
      TranslationDock.floating => Rect.zero,
    };
  }

  static double clampDockExtent(TranslationDock dock, Rect bounds, double extent) {
    final room = dock == TranslationDock.bottom ? bounds.height * .62 : bounds.width * .55;
    final least = dock == TranslationDock.bottom ? 150.0 : TranslationLayout.minDockExtent;
    return extent.clamp(math.min(least, room), math.max(least, room)).toDouble();
  }

  /// A pinned floating window's rectangle within [area].
  static Rect pinnedRect(TranslationLayout layout, Rect area) {
    final w = layout.width
        .clamp(math.min(TranslationLayout.minWidth, area.width), math.max(area.width, 1.0))
        .toDouble();
    final h = layout.height
        .clamp(math.min(TranslationLayout.minHeight, area.height), math.max(area.height, 1.0))
        .toDouble();
    final a = layout.alignment ?? const Alignment(0, .9);
    return Rect.fromLTWH(
      area.left + (area.width - w) * (a.x + 1) / 2,
      area.top + (area.height - h) * (a.y + 1) / 2,
      w,
      h,
    );
  }

  @override
  State<TranslationOverlay> createState() => _TranslationOverlayState();
}

class _TranslationOverlayState extends State<TranslationOverlay> with SingleTickerProviderStateMixin {
  TranslationController get c => widget.controller;

  late final LiquidMotion _m = LiquidMotion(vsync: this);
  late final SpringValue _show = _m.spring(0, spec: LiquidSprings.droplet, epsilon: .002);
  late final SpringValue _l = _m.spring(0, spec: _glide, epsilon: .3);
  late final SpringValue _t = _m.spring(0, spec: _glide, epsilon: .3);
  late final SpringValue _r = _m.spring(0, spec: _glide, epsilon: .3);
  late final SpringValue _b = _m.spring(0, spec: _glide, epsilon: .3);

  /// Raised under the finger, and the wobble of a window being thrown about.
  late final SpringValue _lift = _m.spring(0, spec: LiquidSprings.lift, epsilon: .002);
  late final SpringValue _jx = _m.spring(0, spec: LiquidSprings.jelly, epsilon: .05);
  late final SpringValue _jy = _m.spring(0, spec: LiquidSprings.jelly, epsilon: .05);

  /// Over a dock zone the window draws in, ready to snap.
  late final SpringValue _snap = _m.spring(0, spec: LiquidSprings.hover, epsilon: .002);

  static const _glide = SpringSpec(420, .82);
  static final _settle = SpringSpec.duration(460, bounce: .26);
  static final _dismiss = SpringSpec.duration(200);

  final _window = GlobalKey();

  /// The springs hold the window's real place.
  bool _placed = false;

  /// While the header is dragged: where the window is held and where it is.
  Offset? _grab;
  Rect? _drag;
  TranslationDock? _zone;

  /// While an edge or corner is dragged.
  Rect? _resizeStart;
  Offset? _resizeOrigin;

  /// The selection a following window is placed against, and whether it
  /// sits above it (held by its bottom edge, so it grows upward).
  Rect? _anchor;
  Object? _anchorKey;
  bool _above = false;

  /// A following window's own height, as last laid out.
  double? _natural;

  @override
  void initState() {
    super.initState();
    // The stretch of a moving window relaxes by itself once it slows down.
    _m.beforeStep = (dt) {
      final keep = math.pow(.0005, dt).toDouble();
      if (_jx.target != 0) _jx.animateTo(_jx.target.abs() < .05 ? 0 : _jx.target * keep);
      if (_jy.target != 0) _jy.animateTo(_jy.target.abs() < .05 ? 0 : _jy.target * keep);
    };
    c.open.addListener(_sync);
    c.layout.addListener(_sync);
    widget.anchorChanges?.addListener(_refreshAnchor);
    _anchor = widget.anchor?.call();
    _anchorKey = widget.anchorKey;
    if (c.open.value) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _sync();
      });
    }
  }

  @override
  void didUpdateWidget(covariant TranslationOverlay old) {
    super.didUpdateWidget(old);
    if (old.anchorChanges != widget.anchorChanges) {
      old.anchorChanges?.removeListener(_refreshAnchor);
      widget.anchorChanges?.addListener(_refreshAnchor);
    }
    if (old.area != widget.area || old.dockBounds != widget.dockBounds || old.compact != widget.compact) {
      _retarget(jump: _drag == null && _resizeStart == null);
    }
    _refreshAnchor(rebuild: false);
  }

  @override
  void dispose() {
    c.open.removeListener(_sync);
    c.layout.removeListener(_sync);
    widget.anchorChanges?.removeListener(_refreshAnchor);
    _m.dispose();
    super.dispose();
  }

  TranslationLayout get _layout => c.layout.value;
  bool get _following =>
      _layout.dock == TranslationDock.floating && !_layout.pinned && _drag == null && _resizeStart == null;

  /// A dock that cannot be used in this layout (the bottom on a wide window,
  /// a side on a phone) is shown floating.
  TranslationDock get _dock => TranslationOverlay.effectiveDock(_layout.dock, compact: widget.compact);

  void _sync() {
    if (!mounted) return;
    final open = c.open.value;
    _m.reduceMotion = Motion.reduced(context);
    if (open) {
      final appearing = _show.target != 1;
      if (appearing) _show.animateTo(1, LiquidSprings.droplet);
      if (_following) {
        _anchor = widget.anchor?.call();
        _chooseSide();
        _placeFollow(jump: appearing && _show.value < .05);
      } else {
        _retarget(jump: _show.value < .05);
      }
    } else {
      _show.animateTo(0, _dismiss);
    }
    _m.kick();
    setState(() {});
  }

  // ------------------------------------------------------ following a selection

  double get _followWidth {
    final area = widget.area;
    return math
        .min(_layout.width, area.width)
        .clamp(math.min(TranslationLayout.minWidth, area.width), area.width)
        .toDouble();
  }

  static const _gap = 10.0;

  bool get _toolbarAbove {
    final a = _anchor;
    return a != null && a.top - widget.area.top >= _toolbarClearance;
  }

  /// Room for the window below and above the selection (and its toolbar).
  (double below, double above) get _room {
    final a = _anchor!, area = widget.area;
    final toolbarAbove = _toolbarAbove;
    return (
      area.bottom - (a.bottom + _gap + (toolbarAbove ? 0 : _toolbarClearance)),
      a.top - _gap - (toolbarAbove ? _toolbarClearance : 0) - area.top,
    );
  }

  /// Below the selection when the window fits there (its toolbar usually
  /// sits above), otherwise on the roomier side. Decided once per placement,
  /// so a translation growing as it streams never makes the window jump
  /// across the selection.
  void _chooseSide() {
    final a = _anchor;
    if (a == null || !a.overlaps(widget.area.inflate(1))) {
      _above = true;
      return;
    }
    final (below, above) = _room;
    final wanted = math.min(_natural ?? 170, _layout.height + 80);
    _above = !(below >= wanted || below >= above);
  }

  /// How tall a following window may grow: the room on its side.
  double get _followMaxHeight {
    final area = widget.area;
    final most = math.min(_layout.height + 80, area.height);
    final a = _anchor;
    if (a == null || !a.overlaps(area.inflate(1))) return math.min(most, area.height * .5);
    final (below, above) = _room;
    return (_above ? above : below).clamp(math.min(130.0, most), most).toDouble();
  }

  /// The edge the window is held by: its top below the selection, its
  /// bottom above it.
  Rect _followTarget() {
    final area = widget.area, w = _followWidth;
    final h = math.min(_natural ?? 170, _followMaxHeight);
    double clampX(double x) => x.clamp(area.left, math.max(area.left, area.right - w)).toDouble();
    final a = _anchor;
    if (a == null || !a.overlaps(area.inflate(1))) {
      return Rect.fromLTWH(clampX(area.center.dx - w / 2), area.bottom - h, w, h);
    }
    final x = clampX(a.center.dx - w / 2);
    final toolbarAbove = _toolbarAbove;
    if (_above) {
      final bottom = math.max(area.top + h, a.top - _gap - (toolbarAbove ? _toolbarClearance : 0));
      return Rect.fromLTRB(x, bottom - h, x + w, bottom);
    }
    final top = math.min(area.bottom - h, a.bottom + _gap + (toolbarAbove ? 0 : _toolbarClearance));
    return Rect.fromLTWH(x, top, w, h);
  }

  void _placeFollow({required bool jump, SpringSpec? spec}) {
    if (!_following) return;
    final target = _followTarget();
    if (jump || !_placed) {
      _hold(target);
    } else {
      final s = spec ?? _glide;
      _l.animateTo(target.left, s);
      _t.animateTo(target.top, s);
      _r.animateTo(target.right, s);
      _b.animateTo(target.bottom, s);
    }
    _placed = true;
    _m.kick();
  }

  /// The page scrolled or zoomed under a following window: it rides along
  /// at once (a glide under way included). A new selection: it glides to its
  /// new place.
  void _refreshAnchor({bool rebuild = true}) {
    final next = widget.anchor?.call();
    final previous = _anchor;
    final same = widget.anchorKey != null && widget.anchorKey == _anchorKey;
    _anchorKey = widget.anchorKey;
    if (next == previous) return;
    _anchor = next;
    if (!_following || !c.open.value) return;
    if (same && next != null && previous != null) {
      if ((next.width - previous.width).abs() < .5 && (next.height - previous.height).abs() < .5) {
        final d = next.topLeft - previous.topLeft;
        for (final (s, dv) in [(_l, d.dx), (_r, d.dx), (_t, d.dy), (_b, d.dy)]) {
          final target = s.target + dv, velocity = s.velocity;
          s
            ..jumpTo(s.value + dv)
            ..velocity = velocity
            ..animateTo(target);
        }
      } else {
        _placeFollow(jump: true);
      }
    } else {
      _chooseSide();
      _placeFollow(jump: _show.value < .15);
    }
    if (rebuild) setState(() {});
  }

  void _onNaturalSize(Size size) {
    if (!mounted) return;
    final first = _natural == null;
    if (!first && (_natural! - size.height).abs() < .5) return;
    _natural = size.height;
    if (!_following) return;
    if (first) _chooseSide();
    // Held by the edge nearest the selection, the window grows away from it
    // by itself; only a first placement needs its height.
    final target = _followTarget();
    _r.animateTo(target.right);
    _l.animateTo(target.left);
    if (_above) {
      _b.animateTo(target.bottom);
      _t.jumpTo(_b.value - size.height);
    } else {
      _t.animateTo(target.top);
      _b.jumpTo(_t.value + size.height);
    }
    if (first) _placeFollow(jump: _show.value < .15);
    _m.kick();
  }

  // ------------------------------------------------------- pinned and docked

  /// Where the window belongs now, outside a gesture.
  Rect? _home() {
    final dock = _dock;
    if (dock.docked) return TranslationOverlay.dockRect(dock, widget.dockBounds, _layout.dockExtent);
    if (_layout.pinned) return TranslationOverlay.pinnedRect(_layout, widget.area);
    return null;
  }

  void _retarget({required bool jump}) {
    final home = _home();
    if (home == null) {
      _placeFollow(jump: jump);
      return;
    }
    if (jump || !_placed) {
      _hold(home);
    } else {
      _l.animateTo(home.left, _settle);
      _t.animateTo(home.top, _settle);
      _r.animateTo(home.right, _settle);
      _b.animateTo(home.bottom, _settle);
    }
    _placed = true;
    _m.kick();
  }

  Rect get _springRect => Rect.fromLTRB(_l.value, _t.value, math.max(_l.value, _r.value), math.max(_t.value, _b.value));

  /// Where the window is on screen now, in this widget's coordinates.
  Rect? _measured() {
    final box = _window.currentContext?.findRenderObject() as RenderBox?;
    final me = context.findRenderObject() as RenderBox?;
    if (box == null || me == null || !box.hasSize || !box.attached) return null;
    return me.globalToLocal(box.localToGlobal(Offset.zero)) & box.size;
  }

  void _hold(Rect rect) {
    _l.jumpTo(rect.left);
    _t.jumpTo(rect.top);
    _r.jumpTo(rect.right);
    _b.jumpTo(rect.bottom);
    _placed = true;
  }

  // ---------------------------------------------------------------- moving

  void _moveStart(DragStartDetails d) {
    final me = context.findRenderObject() as RenderBox?;
    final now = _measured();
    if (me == null || now == null) return;
    final finger = me.globalToLocal(d.globalPosition);
    var rect = now;
    if (_dock.docked) {
      // Out of the dock at the floating size, still under the finger.
      final w = _layout.width.clamp(TranslationLayout.minWidth, widget.area.width).toDouble();
      final h = _layout.height.clamp(TranslationLayout.minHeight, widget.area.height).toDouble();
      final fx = ((finger.dx - now.left) / now.width).clamp(.1, .9);
      rect = Rect.fromLTWH(finger.dx - w * fx, finger.dy - 20, w, h);
    } else if (_following) {
      rect = Rect.fromLTWH(now.left, now.top, now.width, math.max(now.height, TranslationLayout.minHeight));
    }
    _hold(rect);
    _lift.animateTo(1, LiquidSprings.press);
    _m.kick();
    setState(() {
      _grab = finger - rect.topLeft;
      _drag = rect;
      _zone = null;
    });
  }

  void _moveUpdate(DragUpdateDetails d) {
    final grab = _grab, drag = _drag;
    final me = context.findRenderObject() as RenderBox?;
    if (grab == null || drag == null || me == null) return;
    final finger = me.globalToLocal(d.globalPosition);
    final size = drag.size;
    final pane = Offset.zero & me.size;
    final topLeft = Offset(
      (finger.dx - grab.dx).clamp(pane.left - size.width * .6, pane.right - size.width * .4),
      (finger.dy - grab.dy).clamp(pane.top, math.max(pane.top, pane.bottom - 44)),
    );
    final rect = topLeft & size;
    TranslationDock? zone;
    final area = widget.area;
    if (widget.compact) {
      if (finger.dy >= area.bottom - _dockZone) zone = TranslationDock.bottom;
    } else if (widget.dockBounds.width >= TranslationLayout.minDockExtent * 2.2) {
      if (finger.dx <= area.left + _dockZone) zone = TranslationDock.left;
      if (finger.dx >= area.right - _dockZone) zone = TranslationDock.right;
    }
    _hold(rect);
    // The glass stretches with the speed it is moved at, and wobbles back.
    _jx.animateTo((_jx.target + d.delta.dx * 1.4).clamp(-26.0, 26.0));
    _jy.animateTo((_jy.target + d.delta.dy * 1.4).clamp(-26.0, 26.0));
    if (zone != _zone) {
      lightHaptic();
      _snap.animateTo(zone == null ? 0 : 1, LiquidSprings.hover);
    }
    _m.kick();
    setState(() {
      _drag = rect;
      _zone = zone;
    });
  }

  void _moveEnd([DragEndDetails? _]) {
    final drag = _drag, zone = _zone;
    _lift.animateTo(0, LiquidSprings.lift);
    _snap.animateTo(0, LiquidSprings.hover);
    _m.kick();
    setState(() {
      _grab = null;
      _drag = null;
      _zone = null;
    });
    if (drag == null) return;
    if (zone != null) {
      c.updateLayout((l) => l.copyWith(dock: zone, pinned: true));
      _retarget(jump: false);
      return;
    }
    // Lands where it was let go; within a snap of an edge it rests on it.
    final area = widget.area;
    const snap = 22.0;
    final w = math.min(drag.width, area.width), h = math.min(drag.height, area.height);
    var left = drag.left.clamp(area.left, math.max(area.left, area.right - w)).toDouble();
    var top = drag.top.clamp(area.top, math.max(area.top, area.bottom - h)).toDouble();
    if (left - area.left < snap) left = area.left;
    if (area.right - (left + w) < snap) left = area.right - w;
    if (top - area.top < snap) top = area.top;
    if (area.bottom - (top + h) < snap) top = area.bottom - h;
    final freeX = area.width - w, freeY = area.height - h;
    final alignment = Alignment(
      freeX <= 0 ? 0 : ((left - area.left) / freeX * 2 - 1).clamp(-1.0, 1.0),
      freeY <= 0 ? 0 : ((top - area.top) / freeY * 2 - 1).clamp(-1.0, 1.0),
    );
    c.updateLayout(
      (l) => l.copyWith(dock: TranslationDock.floating, pinned: true, alignment: alignment, width: w, height: h),
    );
    _retarget(jump: false);
  }

  // -------------------------------------------------------------- resizing

  void _resizeStartAt(DragStartDetails d) {
    final following = _following;
    final now = _placed && !following ? _springRect : _measured();
    if (now == null) return;
    _hold(now);
    setState(() {
      _resizeStart = now;
      _resizeOrigin = d.globalPosition;
    });
  }

  void _resizeUpdate(DragUpdateDetails d) {
    final start = _resizeStart, origin = _resizeOrigin;
    if (start == null || origin == null) return;
    final delta = d.globalPosition - origin;
    final dock = _dock;
    switch (dock) {
      case TranslationDock.right:
        c.updateLayout(
          (l) => l.copyWith(
            dockExtent: TranslationOverlay.clampDockExtent(dock, widget.dockBounds, start.width - delta.dx),
          ),
        );
      case TranslationDock.left:
        c.updateLayout(
          (l) => l.copyWith(
            dockExtent: TranslationOverlay.clampDockExtent(dock, widget.dockBounds, start.width + delta.dx),
          ),
        );
      case TranslationDock.bottom:
        c.updateLayout(
          (l) => l.copyWith(
            dockExtent: TranslationOverlay.clampDockExtent(dock, widget.dockBounds, start.height - delta.dy),
          ),
        );
      case TranslationDock.floating:
        final area = widget.area;
        final w = (start.width + delta.dx)
            .clamp(TranslationLayout.minWidth, math.max(TranslationLayout.minWidth, area.right - start.left))
            .toDouble();
        final h = (start.height + delta.dy)
            .clamp(TranslationLayout.minHeight, math.max(TranslationLayout.minHeight, area.bottom - start.top))
            .toDouble();
        _hold(Rect.fromLTWH(start.left, start.top, w, h));
        setState(() {});
    }
    if (dock.docked) _retarget(jump: true);
  }

  void _resizeEnd([DragEndDetails? _]) {
    final start = _resizeStart;
    final pinned = _layout.pinned;
    setState(() {
      _resizeStart = null;
      _resizeOrigin = null;
    });
    if (start == null || _dock.docked) return;
    final rect = _springRect, area = widget.area;
    if (!pinned) {
      // A following window keeps following; it remembers the size.
      c.updateLayout((l) => l.copyWith(width: rect.width, height: rect.height));
      _natural = null;
      _placeFollow(jump: true);
      return;
    }
    final freeX = area.width - rect.width, freeY = area.height - rect.height;
    c.updateLayout(
      (l) => l.copyWith(
        width: rect.width,
        height: rect.height,
        alignment: Alignment(
          freeX <= 0 ? 0 : ((rect.left - area.left) / freeX * 2 - 1).clamp(-1.0, 1.0),
          freeY <= 0 ? 0 : ((rect.top - area.top) / freeY * 2 - 1).clamp(-1.0, 1.0),
        ),
      ),
    );
  }

  // --------------------------------------------------------------- actions

  void _togglePin() {
    if (_dock.docked) {
      // Out of the dock, floating near the side it was on.
      final x = switch (_dock) {
        TranslationDock.left => -.92,
        TranslationDock.right => .92,
        _ => 0.0,
      };
      c.updateLayout(
        (l) => l.copyWith(
          dock: TranslationDock.floating,
          pinned: true,
          alignment: Alignment(x, _dock == TranslationDock.bottom ? .95 : .2),
        ),
      );
      return;
    }
    if (!_layout.pinned) {
      // Pinned where it stands.
      final now = _measured();
      final area = widget.area;
      if (now != null) {
        _hold(now);
        final freeX = area.width - now.width, freeY = area.height - now.height;
        c.updateLayout(
          (l) => l.copyWith(
            pinned: true,
            height: math.max(now.height, TranslationLayout.minHeight),
            alignment: Alignment(
              freeX <= 0 ? 0 : ((now.left - area.left) / freeX * 2 - 1).clamp(-1.0, 1.0),
              freeY <= 0 ? 0 : ((now.top - area.top) / freeY * 2 - 1).clamp(-1.0, 1.0),
            ),
          ),
        );
        return;
      }
    }
    c.togglePinned();
  }

  /// The passage on show as a glossary entry to start from: a term and the
  /// first sense of its translation.
  GlossaryEntry? get _draftTerm {
    final job = c.job.value;
    final source = job.source.trim();
    if (source.isEmpty || source.length > 48 || source.contains('\n')) return null;
    final first = job.result.trim().split('\n').first;
    final sense = first.split(RegExp(r'[；;，,、。]')).first.trim();
    return GlossaryEntry(source, sense);
  }

  Future<void> _menu(BuildContext anchor, [GlassMenuDrag? drag]) async {
    final s = c.settings;
    final dock = _dock;
    final draft = c.job.value.phase == TranslationPhase.done ? _draftTerm : null;
    final v = await showGlassMenu<String>(
      context: anchor,
      anchor: globalRectOf(anchor),
      drag: drag,
      width: 236,
      entries: [
        MenuItem(value: 'auto', label: '划词即译', icon: Icons.ads_click_rounded, checked: s.autoTranslate),
        const MenuDivider(),
        MenuItem(value: 'float', label: '浮在页面上', icon: Icons.picture_in_picture_alt_rounded, checked: !dock.docked),
        if (!widget.compact) ...[
          MenuItem(
            value: 'left',
            label: '贴靠左侧',
            icon: Icons.border_left_rounded,
            checked: dock == TranslationDock.left,
          ),
          MenuItem(
            value: 'right',
            label: '贴靠右侧',
            icon: Icons.border_right_rounded,
            checked: dock == TranslationDock.right,
          ),
        ] else
          MenuItem(
            value: 'bottom',
            label: '贴靠底部',
            icon: Icons.border_bottom_rounded,
            checked: dock == TranslationDock.bottom,
          ),
        const MenuDivider(),
        if (draft != null)
          MenuItem(value: 'term', label: '加入术语表…', subtitle: draft.term, icon: Icons.bookmark_add_outlined),
        if (c.job.value.source.isNotEmpty)
          const MenuItem(value: 'source', label: '复制原文', icon: Icons.content_copy_rounded),
        MenuBranch(
          label: '偏好',
          icon: Icons.tune_rounded,
          entries: [
            MenuItem(
              value: 'glossary',
              label: '术语表…',
              subtitle: s.glossary.isEmpty ? null : '${s.glossary.length} 条',
              icon: Icons.menu_book_rounded,
            ),
            const MenuItem(value: 'requirements', label: '翻译要求…', icon: Icons.tune_rounded),
            const MenuItem(value: 'setup', label: '翻译服务设置…', icon: Icons.settings_outlined),
          ],
        ),
      ],
    );
    if (!mounted || v == null) return;
    switch (v) {
      case 'auto':
        unawaited(c.updateSettings((s) => s.copyWith(autoTranslate: !s.autoTranslate)));
      case 'float':
        if (dock.docked) _togglePin();
      case 'left' || 'right' || 'bottom':
        c.dockTo(TranslationDock.values.byName(v));
      case 'term':
        await showGlossaryEditor(context, c, draft: draft);
        if (mounted && c.job.value.source.isNotEmpty) c.translate(c.job.value.source);
      case 'source':
        await Clipboard.setData(ClipboardData(text: c.job.value.source));
        widget.onCopied?.call('已复制原文');
      case 'glossary':
        await showGlossaryEditor(context, c);
        if (mounted && c.job.value.source.isNotEmpty) c.translate(c.job.value.source);
      case 'requirements':
        await showTranslationRequirements(context, c);
      case 'setup':
        widget.onSetup();
    }
  }

  Future<void> _pickLanguage(BuildContext anchor) async {
    final current = c.job.value.phase == TranslationPhase.idle ? c.settings.target : c.job.value.target;
    final l = await pickTranslationLanguage(anchor, current: current);
    if (l == null || !mounted) return;
    await c.updateSettings((s) => s.copyWith(target: l, secondary: s.secondary == l ? s.target : s.secondary));
    final source = c.job.value.source;
    if (source.isNotEmpty) c.translate(source, force: true);
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, limits) => AnimatedBuilder(
        animation: _m,
        builder: (context, _) {
          final show = _show.value;
          if (show <= .004 && !c.open.value) return const SizedBox.shrink();
          final dock = _dock;
          final following = _following;
          final pane = limits.biggest;
          final rect = _springRect;

          // Grows out of (and back into) the side nearest what it belongs
          // to: the selection, or the edge it is docked to.
          final origin = switch (dock) {
            TranslationDock.left => Alignment.centerLeft,
            TranslationDock.right => Alignment.centerRight,
            TranslationDock.bottom => Alignment.bottomCenter,
            TranslationDock.floating when following => _above ? Alignment.bottomCenter : Alignment.topCenter,
            TranslationDock.floating => Alignment.center,
          };
          final lift = _lift.value.clamp(0.0, 1.2), snap = _snap.value.clamp(0.0, 1.0);
          final ex = (_jx.value.abs() / 600).clamp(0.0, .045), ey = (_jy.value.abs() / 600).clamp(0.0, .045);
          final base = (1 + .018 * lift - .05 * snap) * (.92 + .08 * show);
          final scale = Matrix4.diagonal3Values(base * (1 + ex - ey * .5), base * (1 + ey - ex * .5), 1);

          final window = _TranslationWindow(
            key: _window,
            controller: c,
            dock: dock,
            pinned: _layout.pinned || _drag != null,
            following: following,
            compact: widget.compact,
            lifted: _drag != null,
            onMoveStart: _moveStart,
            onMoveUpdate: _moveUpdate,
            onMoveEnd: _moveEnd,
            onResizeStart: _resizeStartAt,
            onResizeUpdate: _resizeUpdate,
            onResizeEnd: _resizeEnd,
            onTogglePin: _togglePin,
            onClose: c.hide,
            onMenu: _menu,
            onLanguage: _pickLanguage,
            onSetup: widget.onSetup,
            onCopied: widget.onCopied,
          );
          // The same widgets in every manner, so a window taken out of
          // following, out of a dock or into one keeps its gesture.
          final placed = Positioned(
            left: rect.left,
            width: following ? _followWidth : rect.width,
            top: following && _above ? null : rect.top,
            bottom: following && _above ? pane.height - rect.bottom : null,
            height: following ? null : rect.height,
            child: IgnorePointer(
              ignoring: !c.open.value,
              child: Opacity(
                opacity: (show.clamp(0.0, 1.0) * (1 - .14 * snap)).clamp(0.0, 1.0),
                child: Transform(
                  alignment: origin,
                  transform: scale,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: following ? _followMaxHeight : double.infinity),
                    child: _ReportSize(onSize: _onNaturalSize, child: window),
                  ),
                ),
              ),
            ),
          );
          final zone = _zone;
          return Stack(
            fit: StackFit.expand,
            children: [
              if (zone != null)
                Positioned.fromRect(
                  rect: TranslationOverlay.dockRect(zone, widget.dockBounds, _layout.dockExtent),
                  child: IgnorePointer(child: _DockPreview(dock: zone)),
                ),
              placed,
            ],
          );
        },
      ),
    );
  }
}

/// Tells its owner the size its child was laid out at, after the frame.
class _ReportSize extends SingleChildRenderObjectWidget {
  const _ReportSize({required this.onSize, required super.child});

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderReportSize(onSize);

  @override
  void updateRenderObject(BuildContext context, _RenderReportSize renderObject) => renderObject.onSize = onSize;
}

class _RenderReportSize extends RenderProxyBox {
  _RenderReportSize(this.onSize);

  ValueChanged<Size> onSize;
  Size? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (_last == size) return;
    _last = size;
    final s = size;
    WidgetsBinding.instance.addPostFrameCallback((_) => onSize(s));
  }
}

/// Shows where a window let go of here would dock.
class _DockPreview extends StatelessWidget {
  const _DockPreview({required this.dock});

  final TranslationDock dock;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Motion.reduced(context) ? Duration.zero : const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.scale(scale: .97 + .03 * t, child: child),
      ),
      child: DecoratedBox(
        key: ValueKey('translation-dock-preview-${dock.name}'),
        decoration: ShapeDecoration(
          color: scheme.primary.withValues(alpha: .12),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(color: scheme.primary.withValues(alpha: .55), width: 1.5),
          ),
        ),
        child: Center(
          child: Icon(
            switch (dock) {
              TranslationDock.left => Icons.border_left_rounded,
              TranslationDock.right => Icons.border_right_rounded,
              _ => Icons.border_bottom_rounded,
            },
            size: 30,
            color: scheme.primary,
          ),
        ),
      ),
    );
  }
}

/// The glass window itself: a header to hold, the passage and its
/// translation, and an edge or corner to resize by.
/// How the window's height follows its content: quick, with a soft landing.
final _bodySpring = SpringDescription.withDampingRatio(mass: 1, stiffness: 380, ratio: .86);

class _TranslationWindow extends StatelessWidget {
  const _TranslationWindow({
    super.key,
    required this.controller,
    required this.dock,
    required this.pinned,
    required this.following,
    required this.compact,
    required this.lifted,
    required this.onMoveStart,
    required this.onMoveUpdate,
    required this.onMoveEnd,
    required this.onResizeStart,
    required this.onResizeUpdate,
    required this.onResizeEnd,
    required this.onTogglePin,
    required this.onClose,
    required this.onMenu,
    required this.onLanguage,
    required this.onSetup,
    this.onCopied,
  });

  final TranslationController controller;
  final TranslationDock dock;
  final bool pinned, following, compact, lifted;
  final GestureDragStartCallback onMoveStart, onResizeStart;
  final GestureDragUpdateCallback onMoveUpdate, onResizeUpdate;
  final GestureDragEndCallback onMoveEnd, onResizeEnd;
  final VoidCallback onTogglePin, onClose, onSetup;
  final GlassMenuOpener onMenu;
  final void Function(BuildContext anchor) onLanguage;
  final ValueChanged<String>? onCopied;

  @override
  Widget build(BuildContext context) {
    final docked = dock.docked;
    final radius = docked ? 26.0 : 22.0;
    final body = Column(
      mainAxisSize: following ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(
          controller: controller,
          dock: dock,
          pinned: pinned,
          compact: compact,
          onMoveStart: onMoveStart,
          onMoveUpdate: onMoveUpdate,
          onMoveEnd: onMoveEnd,
          onResizeStart: onResizeStart,
          onResizeUpdate: onResizeUpdate,
          onResizeEnd: onResizeEnd,
          onTogglePin: onTogglePin,
          onClose: onClose,
          onMenu: onMenu,
          onLanguage: onLanguage,
        ),
        Flexible(
          fit: following ? FlexFit.loose : FlexFit.tight,
          child: RepaintBoundary(
            child: SpringSize(
              alignment: Alignment.topCenter,
              spring: _bodySpring,
              child: _Body(controller: controller, onSetup: onSetup, onCopied: onCopied),
            ),
          ),
        ),
      ],
    );
    final resize = switch (dock) {
      TranslationDock.right => _EdgeHandle(
        alignment: Alignment.centerLeft,
        cursor: SystemMouseCursors.resizeColumn,
        onStart: onResizeStart,
        onUpdate: onResizeUpdate,
        onEnd: onResizeEnd,
      ),
      TranslationDock.left => _EdgeHandle(
        alignment: Alignment.centerRight,
        cursor: SystemMouseCursors.resizeColumn,
        onStart: onResizeStart,
        onUpdate: onResizeUpdate,
        onEnd: onResizeEnd,
      ),
      TranslationDock.bottom => null, // The header's grabber resizes it.
      TranslationDock.floating => _CornerHandle(onStart: onResizeStart, onUpdate: onResizeUpdate, onEnd: onResizeEnd),
    };
    return Semantics(
      container: true,
      label: '翻译窗口',
      explicitChildNodes: true,
      child: LiquidGlass(
        borderRadius: radius,
        variant: GlassVariant.thick,
        shadow: lifted ? GlassShadow.lens : GlassShadow.menu,
        child: Material(
          type: MaterialType.transparency,
          // The same structure in every manner: a window that starts to be
          // dragged out of following the selection keeps its gesture.
          child: Stack(
            children: [
              body,
              if (resize != null) Positioned.fill(child: resize),
            ],
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.controller,
    required this.dock,
    required this.pinned,
    required this.compact,
    required this.onMoveStart,
    required this.onMoveUpdate,
    required this.onMoveEnd,
    required this.onResizeStart,
    required this.onResizeUpdate,
    required this.onResizeEnd,
    required this.onTogglePin,
    required this.onClose,
    required this.onMenu,
    required this.onLanguage,
  });

  final TranslationController controller;
  final TranslationDock dock;
  final bool pinned, compact;
  final GestureDragStartCallback onMoveStart, onResizeStart;
  final GestureDragUpdateCallback onMoveUpdate, onResizeUpdate;
  final GestureDragEndCallback onMoveEnd, onResizeEnd;
  final VoidCallback onTogglePin, onClose;
  final GlassMenuOpener onMenu;
  final void Function(BuildContext anchor) onLanguage;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final docked = dock.docked;
    final small = IconButton.styleFrom(
      minimumSize: const Size(32, 32),
      fixedSize: const Size(34, 34),
      padding: EdgeInsets.zero,
      tapTargetSize: compact ? MaterialTapTargetSize.padded : MaterialTapTargetSize.shrinkWrap,
    );
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 2),
      child: Row(
        children: [
          Icon(Icons.translate_rounded, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Text('翻译', style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(width: 6),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: ValueListenableBuilder<TranslationJob>(
                valueListenable: controller.job,
                builder: (context, job, _) => ListenableBuilder(
                  listenable: controller,
                  builder: (context, _) {
                    final target = job.phase == TranslationPhase.idle ? controller.settings.target : job.target;
                    return Builder(
                      builder: (anchor) => Tooltip(
                        message: '翻译为…',
                        child: InkWell(
                          key: const ValueKey('translation-language'),
                          customBorder: const StadiumBorder(),
                          onTap: () => onLanguage(anchor),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.arrow_forward_rounded, size: 13, color: scheme.onSurfaceVariant),
                                const SizedBox(width: 3),
                                Flexible(
                                  child: Text(
                                    target.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: context.text.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
                                  ),
                                ),
                                Icon(Icons.expand_more_rounded, size: 15, color: scheme.onSurfaceVariant),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          ValueListenableBuilder<TranslationJob>(
            valueListenable: controller.job,
            builder: (context, job, _) => AnimatedOpacity(
              opacity: job.busy ? 1 : 0,
              duration: Motion.short,
              child: const Padding(padding: EdgeInsets.only(right: 4), child: MorphLoader(size: 18)),
            ),
          ),
          IconButton(
            key: const ValueKey('translation-pin'),
            style: small,
            iconSize: 18,
            tooltip: docked ? '改为浮动窗口' : (pinned ? '取消固定（随选区出现）' : '固定窗口'),
            isSelected: pinned && !docked,
            onPressed: onTogglePin,
            icon: AnimatedRotation(
              turns: pinned || docked ? 0 : -.09,
              duration: Motion.reduced(context) ? Duration.zero : Motion.medium,
              curve: Motion.spatialCurve,
              child: AnimatedSwitcher(
                duration: Motion.reduced(context) ? Duration.zero : Motion.short,
                transitionBuilder: (child, a) => ScaleTransition(scale: a, child: child),
                child: Icon(
                  docked
                      ? Icons.picture_in_picture_alt_rounded
                      : (pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined),
                  key: ValueKey(docked ? 'dock' : pinned),
                ),
              ),
            ),
            color: pinned && !docked ? scheme.primary : null,
          ),
          MenuIconButton(icon: Icons.more_horiz_rounded, label: '翻译窗口选项', onMenu: onMenu, compact: true),
          IconButton(
            key: const ValueKey('translation-close'),
            style: small,
            iconSize: 18,
            tooltip: '关闭',
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
    final mover = MouseRegion(
      cursor: SystemMouseCursors.move,
      child: GestureDetector(
        key: const ValueKey('translation-header'),
        behavior: HitTestBehavior.translucent,
        onPanStart: onMoveStart,
        onPanUpdate: onMoveUpdate,
        onPanEnd: onMoveEnd,
        onPanCancel: () => onMoveEnd(DragEndDetails()),
        child: row,
      ),
    );
    if (dock != TranslationDock.bottom) return mover;
    // A bottom dock is resized by the grabber over its top edge.
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MouseRegion(
          cursor: SystemMouseCursors.resizeRow,
          child: GestureDetector(
            key: const ValueKey('translation-grabber'),
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: onResizeStart,
            onVerticalDragUpdate: onResizeUpdate,
            onVerticalDragEnd: onResizeEnd,
            child: SizedBox(
              height: 16,
              width: double.infinity,
              child: Center(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: scheme.onSurfaceVariant.withValues(alpha: .35),
                    shape: const StadiumBorder(),
                  ),
                  child: const SizedBox(width: 36, height: 4),
                ),
              ),
            ),
          ),
        ),
        mover,
      ],
    );
  }
}

/// The passage and its translation, or what stands in for them.
class _Body extends StatefulWidget {
  const _Body({required this.controller, required this.onSetup, this.onCopied});

  final TranslationController controller;
  final VoidCallback onSetup;
  final ValueChanged<String>? onCopied;

  @override
  State<_Body> createState() => _BodyState();
}

class _BodyState extends State<_Body> {
  bool _expanded = false;
  String _source = '';

  TranslationController get c => widget.controller;

  Future<void> _copy(String text, String done) async {
    await Clipboard.setData(ClipboardData(text: text));
    widget.onCopied?.call(done);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => ValueListenableBuilder<TranslationJob>(
        valueListenable: c.job,
        builder: (context, job, _) {
          if (job.source != _source) {
            _source = job.source;
            _expanded = false;
          }
          final Widget content;
          if (!c.hasKey) {
            content = _Prompt(
              icon: Icons.key_rounded,
              text: '填写 OpenAI API Key（或兼容服务）后，选中文字即可翻译',
              action: PillButton(
                label: '设置翻译服务',
                icon: Icons.settings_outlined,
                compact: true,
                onPressed: widget.onSetup,
              ),
            );
          } else if (job.phase == TranslationPhase.idle) {
            content = _Prompt(
              icon: Icons.ads_click_rounded,
              text: c.settings.autoTranslate ? '在 PDF 中选中文字，译文会显示在这里' : '选中文字后，点选区工具条上的「翻译」',
            );
          } else {
            content = _passage(context, job);
          }
          final key = !c.hasKey
              ? 'key'
              : job.phase == TranslationPhase.idle
              ? 'idle'
              : 'passage ${job.source.hashCode} ${job.target.name}';
          return AnimatedSwitcher(
            duration: Motion.reduced(context) ? Duration.zero : Motion.medium,
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, .04), end: Offset.zero).animate(a),
                child: child,
              ),
            ),
            layoutBuilder: (current, previous) =>
                Stack(alignment: Alignment.topCenter, children: [...previous, ?current]),
            child: KeyedSubtree(key: ValueKey(key), child: content),
          );
        },
      ),
    );
  }

  Widget _passage(BuildContext context, TranslationJob job) {
    final scheme = context.scheme;
    final failed = job.phase == TranslationPhase.failed;
    final waiting = job.phase == TranslationPhase.waiting;
    final term = job.source.length <= 48 && !job.source.contains('\n') && job.source.split(RegExp(r'\s+')).length <= 3;
    return SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // The passage, folded to a few lines.
          GestureDetector(
            onTap: term ? null : () => setState(() => _expanded = !_expanded),
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 2, 4, 2),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: scheme.primary.withValues(alpha: .5), width: 2)),
              ),
              child: Text(
                job.source,
                key: const ValueKey('translation-source'),
                maxLines: term || _expanded ? null : 3,
                overflow: term || _expanded ? null : TextOverflow.ellipsis,
                style: term
                    ? context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700)
                    : context.text.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.45),
              ),
            ),
          ),
          if (job.terms.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              key: const ValueKey('translation-terms'),
              spacing: 6,
              runSpacing: 6,
              children: [for (final t in job.terms) _TermChip(entry: t)],
            ),
          ],
          const SizedBox(height: 10),
          if (waiting)
            const _Shimmer()
          else if (failed)
            _Failure(
              job: job,
              settingsFix: !c.hasKey || job.errorDetail != null && job.error != null && _isSettingsError(job.error!),
              onRetry: c.retry,
              onSetup: widget.onSetup,
            )
          else if (job.phase == TranslationPhase.streaming)
            Text.rich(
              TextSpan(
                text: job.result,
                children: const [WidgetSpan(alignment: PlaceholderAlignment.middle, child: _Caret())],
              ),
              key: const ValueKey('translation-result'),
              style: context.text.bodyLarge?.copyWith(height: 1.55),
            )
          else
            SelectableText(
              job.result,
              key: const ValueKey('translation-result'),
              style: context.text.bodyLarge?.copyWith(height: 1.55),
            ),
          if (!waiting && !failed && job.result.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                if (job.truncated)
                  Expanded(child: Text('只翻译了前 ${TranslationController.maxChars} 字', style: context.text.labelSmall))
                else
                  const Spacer(),
                _SmallAction(icon: Icons.content_copy_rounded, label: '复制', onTap: () => _copy(job.result, '已复制译文')),
                if (job.phase == TranslationPhase.done)
                  _SmallAction(icon: Icons.refresh_rounded, label: '重译', onTap: c.retry),
              ],
            ),
          ],
        ],
      ),
    );
  }

  static bool _isSettingsError(String error) =>
      error.contains('Key') ||
      error.contains('模型') ||
      error.contains('代理') ||
      error.contains('地址') ||
      error.contains('连接');
}

/// A glossary entry applied to the passage.
class _TermChip extends StatelessWidget {
  const _TermChip({required this.entry});

  final GlossaryEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Tooltip(
      message: '术语表：${entry.term} → ${entry.translation}',
      child: DecoratedBox(
        decoration: ShapeDecoration(color: scheme.primary.withValues(alpha: .1), shape: const StadiumBorder()),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.menu_book_rounded, size: 12, color: scheme.primary),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  '${entry.term} → ${entry.translation}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.labelSmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The end of a translation still being written: a soft pulsing bar.
class _Caret extends StatefulWidget {
  const _Caret();

  @override
  State<_Caret> createState() => _CaretState();
}

class _CaretState extends State<_Caret> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 620));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _a.value = 1;
    } else if (!_a.isAnimating) {
      _a.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: CurvedAnimation(parent: _a, curve: Curves.easeInOut),
    child: Container(
      width: 2.5,
      height: 16,
      margin: const EdgeInsets.only(left: 3),
      decoration: ShapeDecoration(color: context.scheme.primary, shape: const StadiumBorder()),
    ),
  );
}

class _Prompt extends StatelessWidget {
  const _Prompt({required this.icon, required this.text, this.action});

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 26, color: scheme.onSurfaceVariant.withValues(alpha: .7)),
          const SizedBox(height: 8),
          Text(
            text,
            textAlign: TextAlign.center,
            style: context.text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (action != null) ...[const SizedBox(height: 12), action!],
        ],
      ),
    );
  }
}

class _Failure extends StatelessWidget {
  const _Failure({required this.job, required this.settingsFix, required this.onRetry, required this.onSetup});

  final TranslationJob job;
  final bool settingsFix;
  final VoidCallback onRetry, onSetup;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Column(
      key: const ValueKey('translation-error'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(job.error ?? '翻译失败', style: context.text.bodyMedium?.copyWith(color: scheme.error)),
            ),
          ],
        ),
        if (job.errorDetail != null)
          Padding(
            padding: const EdgeInsets.only(left: 26, top: 4),
            child: Text(job.errorDetail!, maxLines: 4, overflow: TextOverflow.ellipsis, style: context.text.bodySmall),
          ),
        const SizedBox(height: 10),
        Row(
          children: [
            const SizedBox(width: 18),
            PillButton(
              label: '重试',
              icon: Icons.refresh_rounded,
              style: PillStyle.tonal,
              compact: true,
              onPressed: onRetry,
            ),
            if (settingsFix) ...[
              const SizedBox(width: 8),
              PillButton(label: '检查设置', style: PillStyle.plain, compact: true, onPressed: onSetup),
            ],
          ],
        ),
      ],
    );
  }
}

class _SmallAction extends StatelessWidget {
  const _SmallAction({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onTap,
    style: TextButton.styleFrom(
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      minimumSize: const Size(0, 32),
    ),
    icon: Icon(icon, size: 16),
    label: Text(label),
  );
}

/// Three soft lines breathing while the translation is on its way.
class _Shimmer extends StatefulWidget {
  const _Shimmer();

  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _a.value = .5;
    } else if (!_a.isAnimating) {
      _a.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = context.scheme.onSurface;
    return Semantics(
      label: '正在翻译',
      child: AnimatedBuilder(
        animation: _a,
        builder: (context, _) {
          final alpha = .07 + .07 * Curves.easeInOut.transform(_a.value);
          Widget line(double fraction) => FractionallySizedBox(
            widthFactor: fraction,
            alignment: Alignment.centerLeft,
            child: Container(
              height: 12,
              margin: const EdgeInsets.symmetric(vertical: 5),
              decoration: ShapeDecoration(
                color: base.withValues(alpha: alpha),
                shape: const StadiumBorder(),
              ),
            ),
          );
          return Column(
            key: const ValueKey('translation-waiting'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [line(.92), line(.78), line(.55)],
          );
        },
      ),
    );
  }
}

/// A strip along a docked window's inner edge that resizes it.
class _EdgeHandle extends StatelessWidget {
  const _EdgeHandle({
    required this.alignment,
    required this.cursor,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
  });

  final Alignment alignment;
  final MouseCursor cursor;
  final GestureDragStartCallback onStart;
  final GestureDragUpdateCallback onUpdate;
  final GestureDragEndCallback onEnd;

  @override
  Widget build(BuildContext context) => Align(
    alignment: alignment,
    child: MouseRegion(
      cursor: cursor,
      child: GestureDetector(
        key: const ValueKey('translation-edge'),
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: onStart,
        onHorizontalDragUpdate: onUpdate,
        onHorizontalDragEnd: onEnd,
        child: const SizedBox(width: 10, height: double.infinity),
      ),
    ),
  );
}

/// The bottom-right corner of a floating window, which resizes it.
class _CornerHandle extends StatelessWidget {
  const _CornerHandle({required this.onStart, required this.onUpdate, required this.onEnd});

  final GestureDragStartCallback onStart;
  final GestureDragUpdateCallback onUpdate;
  final GestureDragEndCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final color = context.scheme.onSurfaceVariant.withValues(alpha: .45);
    return Align(
      alignment: Alignment.bottomRight,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeDownRight,
        child: GestureDetector(
          key: const ValueKey('translation-corner'),
          behavior: HitTestBehavior.opaque,
          onPanStart: onStart,
          onPanUpdate: onUpdate,
          onPanEnd: onEnd,
          child: SizedBox.square(dimension: 22, child: CustomPaint(painter: _GripPainter(color))),
        ),
      ),
    );
  }
}

class _GripPainter extends CustomPainter {
  _GripPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    final r = size.width - 6, b = size.height - 6;
    canvas
      ..drawLine(Offset(r - 8, b), Offset(r, b - 8), paint)
      ..drawLine(Offset(r - 4, b), Offset(r, b - 4), paint);
  }

  @override
  bool shouldRepaint(_GripPainter old) => old.color != color;
}
