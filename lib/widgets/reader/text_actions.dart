import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../design/glass.dart';
import '../../design/colors.dart';
import '../../design/motion.dart';
import '../../design/overlays.dart';
import '../../models/annotation.dart';

enum TextAction {
  comment('批注', Icons.mode_comment_outlined, TextMarkupKind.highlight, Color(0xFFFFD43B)),
  highlight('高亮', Icons.border_color_rounded, TextMarkupKind.highlight, Color(0xFFFFD43B)),
  underline('下划线', Icons.format_underlined_rounded, TextMarkupKind.underline, Color(0xFFEF4444)),
  strike('删除线', Icons.strikethrough_s_rounded, TextMarkupKind.strikethrough, Color(0xFFFB7185));

  const TextAction(this.label, this.icon, this.kind, this.color);
  final String label;
  final IconData icon;
  final TextMarkupKind kind;
  final Color color;
}

List<MenuItem<int>> _colors([Color? current]) => [
  for (final (i, color) in AnnotationColors.swatches.indexed)
    MenuItem(
      value: i,
      label: AnnotationColors.names[i],
      icon: Icons.circle,
      iconColor: color,
      checked: current == color,
    ),
];

/// The actions for selected PDF text, on a glass capsule that behaves like
/// every other liquid selector in Lumina: a pointer resting on an action
/// lights a soft platter, which glides from action to action (its leading
/// edge first, like a drop) as the pointer moves. Pressing lifts the platter
/// into a clear glass lens that magnifies the action beneath it; slide along
/// the capsule and release to choose. Holding a marker opens its colours.
class TextSelectionActions extends StatelessWidget {
  const TextSelectionActions({super.key, required this.onAction, this.onCopy, this.onTranslate});
  final void Function(TextAction action, Color color) onAction;
  final VoidCallback? onCopy;
  final VoidCallback? onTranslate;

  @override
  Widget build(BuildContext context) {
    final items = <_ActionSpec>[
      if (onCopy != null) _ActionSpec(icon: Icons.copy_rounded, label: '复制', onTap: onCopy!),
      if (onTranslate != null) _ActionSpec(icon: Icons.translate_rounded, label: '翻译', onTap: onTranslate!),
      for (final action in TextAction.values)
        _ActionSpec(
          icon: action.icon,
          label: action.label,
          color: action == TextAction.comment ? null : action.color,
          onTap: () => onAction(action, action.color),
          onColor: action == TextAction.comment ? null : (color) => onAction(action, color),
        ),
    ];
    return LayoutBuilder(
      builder: (context, limits) {
        final textScale = MediaQuery.textScalerOf(context).scale(11) / 11;
        final room = limits.maxWidth.isFinite ? limits.maxWidth - _ActionStrip.padding * 2 : 400.0;
        final labels = textScale <= 1.35 && room >= items.length * 54;
        final cell = labels ? math.min(60.0, room / items.length) : (room / items.length).clamp(32.0, 46.0);
        final height = labels ? 50.0 : 44.0;
        // The capsule and the strip are siblings, as in the dock, so the
        // lifted lens samples the capsule's glass instead of nesting in it.
        return Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Stack(
            children: [
              Positioned.fill(
                child: LiquidGlass(
                  borderRadius: height / 2 + _ActionStrip.padding,
                  variant: GlassVariant.thick,
                  shadow: GlassShadow.menu,
                  child: const SizedBox.expand(),
                ),
              ),
              _ActionStrip(items: items, cellWidth: cell.toDouble(), height: height, labels: labels),
            ],
          ),
        );
      },
    );
  }
}

class _ActionSpec {
  const _ActionSpec({required this.icon, required this.label, required this.onTap, this.color, this.onColor});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// The colour a marker applies; shown as a dot beside its icon.
  final Color? color;

  /// Set for markers: holding the action offers its colours.
  final ValueChanged<Color>? onColor;
}

class _ActionStrip extends StatefulWidget {
  const _ActionStrip({required this.items, required this.cellWidth, required this.height, required this.labels});

  static const double padding = 4;

  final List<_ActionSpec> items;
  final double cellWidth, height;
  final bool labels;

  @override
  State<_ActionStrip> createState() => _ActionStripState();
}

class _ActionStripState extends State<_ActionStrip> with SingleTickerProviderStateMixin {
  late final LiquidMotion _m = LiquidMotion(vsync: this);

  /// The highlight under the pointer, gliding like the glass menu's: its
  /// left and right edges (pixels) and strength.
  late final _glide = GlidingHighlight(_m);
  late final SpringValue _lift = _m.spring(0, spec: LiquidSprings.lift);
  late final SpringValue _glow = _m.spring(0, spec: LiquidSprings.glowIn);
  int? _active, _pointer;
  Offset? _touch;

  /// Running once a hovering mouse slips off the strip: it fades only if
  /// the mouse stays off, so grazing the edge does not flicker.
  Timer? _exitGrace;

  /// Set once a hold opened a colour menu: that menu owns the release.
  bool _handedOff = false;

  @override
  void dispose() {
    _exitGrace?.cancel();
    _m.dispose();
    super.dispose();
  }

  int? _indexAt(Offset local, {double slop = 0}) {
    final width = widget.cellWidth * widget.items.length;
    final x = local.dx - _ActionStrip.padding;
    if (x < -slop || x > width + slop) return null;
    if (local.dy < -slop || local.dy > widget.height + _ActionStrip.padding * 2 + slop) return null;
    return (x / widget.cellWidth).floor().clamp(0, widget.items.length - 1);
  }

  void _light(int? i, {double strength = 1}) {
    _exitGrace?.cancel();
    _exitGrace = null;
    if (i == null) {
      _glide.leave();
    } else {
      if (i != _active && _active != null && _pointer != null) lightHaptic();
      // From wherever it still shows, even after a short trip off the edge.
      final left = _ActionStrip.padding + i * widget.cellWidth;
      _glide.moveTo(left, left + widget.cellWidth, strength: strength);
    }
    _active = i;
    _m
      ..reduceMotion = Motion.reduced(context)
      ..kick();
  }

  void _press(PointerDownEvent e) {
    if (_pointer != null || (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryMouseButton)) return;
    final i = _indexAt(e.localPosition);
    if (i == null) return;
    _pointer = e.pointer;
    _handedOff = false;
    _touch = e.localPosition;
    lightHaptic();
    _light(i);
    _lift.animateTo(1, LiquidSprings.press);
    _glow.animateTo(1, LiquidSprings.glowIn);
    _m.kick();
  }

  void _move(PointerMoveEvent e) {
    if (_pointer != e.pointer || _handedOff) return;
    _touch = e.localPosition;
    final i = _indexAt(e.localPosition, slop: 24);
    if (i == null) {
      _light(null);
    } else if (i != _active || _glide.alpha.target < 1) {
      _light(i);
    }
    _m.kick();
  }

  void _release(PointerEvent e, {required bool up}) {
    if (_pointer != e.pointer) return;
    _pointer = null;
    _lift.animateTo(0, LiquidSprings.lift);
    _glow.animateTo(0, LiquidSprings.glowOut);
    final i = up && !_handedOff ? _indexAt(e.localPosition, slop: 24) : null;
    final hovering = e.kind == PointerDeviceKind.mouse && _indexAt(e.localPosition) != null;
    _light(hovering ? _indexAt(e.localPosition) : null, strength: .65);
    if (i != null) widget.items[i].onTap();
  }

  Future<void> _openColors(BuildContext anchor, _ActionSpec item, GlassMenuDrag drag) async {
    _handedOff = true;
    _lift.animateTo(0, LiquidSprings.lift);
    _light(null);
    final i = await showGlassMenu<int>(
      context: anchor,
      anchor: globalRectOf(anchor),
      drag: drag,
      width: 180,
      entries: _colors(item.color),
    );
    if (anchor.mounted && i != null) item.onColor!(AnnotationColors.swatches[i]);
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.items.length;
    return MouseRegion(
      onHover: (e) {
        if (_pointer == null) _light(_indexAt(e.localPosition), strength: .65);
      },
      onExit: (_) {
        if (_pointer == null && _exitGrace == null) {
          _exitGrace = Timer(const Duration(milliseconds: 150), () {
            _exitGrace = null;
            if (mounted && _pointer == null) _light(null);
          });
        }
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _press,
        onPointerMove: _move,
        onPointerUp: (e) => _release(e, up: true),
        onPointerCancel: (e) => _release(e, up: false),
        child: SizedBox(
          width: widget.cellWidth * n + _ActionStrip.padding * 2,
          height: widget.height + _ActionStrip.padding * 2,
          child: AnimatedBuilder(
            animation: _m,
            builder: (context, _) {
              final a = _glide.alpha.value.clamp(0.0, 1.0);
              final up = _lift.value.clamp(0.0, 1.0);
              // The lens swells inside the capsule's rim, never past it, and
              // refracts gently: a lens samples outward from its edge, and
              // past the capsule lies page text, which would show as specks
              // along the lens rim. Over the capsule's even frost a stronger
              // bend would not show anyway.
              final swell = _lift.value.clamp(0.0, 1.2);
              final growX = 3.0 * swell, growY = 1.5 * swell;
              final lens = Rect.fromLTRB(
                _glide.start.value - growX,
                _ActionStrip.padding - growY,
                math.max(_glide.start.value, _glide.end.value) + growX,
                _ActionStrip.padding + widget.height + growY,
              );
              final centre = (lens.center.dx - _ActionStrip.padding) / widget.cellWidth - .5;
              return Stack(
                clipBehavior: Clip.none,
                // Keyed: the platter and lens come and go, and without keys
                // the cells would be rebuilt from scratch whenever they do,
                // dropping a hold that is already under way.
                children: [
                  if (a > .002 && up < .999)
                    Positioned.fromRect(
                      key: const ValueKey('platter'),
                      rect: lens,
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: context.scheme.onSurface.withValues(alpha: .12 * a * (1 - up)),
                          shape: const StadiumBorder(),
                        ),
                      ),
                    ),
                  if (up > .01 && a > .002)
                    Positioned.fromRect(
                      key: const ValueKey('lens'),
                      rect: lens,
                      child: IgnorePointer(
                        child: LiquidGlass(
                          borderRadius: lens.shortestSide / 2,
                          variant: GlassVariant.selectionLens,
                          tint: Colors.white,
                          tintOpacity: (context.colors.isDark ? 0.05 : 0.10) * up,
                          shadow: GlassShadow.lens,
                          shadowOpacity: up * a,
                          lensStrength: 0.35,
                          magnify: 0.10 * up,
                          lensBrightness: context.colors.isDark ? 1 + 0.33 * up : 1 + 0.04 * up,
                          glowAt: _touch == null ? null : _touch! - lens.topLeft,
                          glow: _glow.value,
                          followPress: false,
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                  Positioned(
                    key: const ValueKey('cells'),
                    left: _ActionStrip.padding,
                    top: _ActionStrip.padding,
                    child: Row(
                      children: [
                        for (var i = 0; i < n; i++)
                          _ActionCell(
                            item: widget.items[i],
                            width: widget.cellWidth,
                            height: widget.height,
                            label: widget.labels,
                            magnify: 1 + 0.08 * up * a * (1 - (centre - i).abs()).clamp(0.0, 1.0),
                            onHold: widget.items[i].onColor == null
                                ? null
                                : (anchor, drag) => _openColors(anchor, widget.items[i], drag),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _ActionCell extends StatelessWidget {
  const _ActionCell({
    required this.item,
    required this.width,
    required this.height,
    required this.label,
    required this.magnify,
    this.onHold,
  });

  final _ActionSpec item;
  final double width, height, magnify;
  final bool label;
  final void Function(BuildContext anchor, GlassMenuDrag drag)? onHold;

  @override
  Widget build(BuildContext context) {
    final fg = context.scheme.onSurface;
    final icon = SizedBox(
      width: 26,
      height: 22,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Icon(item.icon, size: 20, color: fg),
          if (item.color != null)
            Positioned(
              right: -1,
              top: 0,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: item.color,
                  shape: CircleBorder(side: BorderSide(color: context.colors.floating, width: 1.2)),
                ),
                child: const SizedBox.square(dimension: 7),
              ),
            ),
        ],
      ),
    );
    Widget cell = SizedBox(
      width: width,
      height: height,
      child: Transform.scale(
        scale: magnify,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            icon,
            if (label) ...[
              const SizedBox(height: 2),
              Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: context.text.labelSmall?.copyWith(color: fg, fontSize: 11, fontWeight: FontWeight.w600, height: 1.1),
              ),
            ],
          ],
        ),
      ),
    );
    if (onHold != null) {
      final content = cell;
      cell = Builder(builder: (anchor) => MenuHoldGesture(onStart: (drag) => onHold!(anchor, drag), child: content));
    }
    final semantics = Semantics(
      button: true,
      label: item.label,
      excludeSemantics: true,
      onTap: item.onTap,
      child: MouseRegion(cursor: SystemMouseCursors.click, child: cell),
    );
    // A label under the icon already names the action; only bare icons get a
    // tooltip.
    return label
        ? semantics
        : Tooltip(message: item.label, triggerMode: TooltipTriggerMode.manual, child: semantics);
  }
}

class AnnotationPreview extends StatelessWidget {
  const AnnotationPreview({
    super.key,
    required this.annotation,
    required this.onClose,
    required this.onEdit,
    required this.onColor,
    required this.onCopy,
    required this.onDelete,
  });
  final PdfAnnotation annotation;
  final VoidCallback onClose, onEdit, onDelete;
  final ValueChanged<String> onCopy;
  final ValueChanged<Color> onColor;

  @override
  Widget build(BuildContext context) {
    final a = annotation;
    final note = a.comment.trim();
    final quote = switch (a) {
      TextMarkupAnnotation() => a.quotedText.trim(),
      StickyNoteAnnotation() => a.quotedText.trim(),
      _ => '',
    };
    final title = switch (a) {
      StickyNoteAnnotation() when a.title.trim().isNotEmpty => a.title.trim(),
      TextMarkupAnnotation() when note.isNotEmpty => '批注',
      _ => a.typeLabel,
    };
    final copy = [if (quote.isNotEmpty) quote, if (note.isNotEmpty) note].join('\n');
    final scheme = context.scheme;
    Future<void> more(BuildContext b, [GlassMenuDrag? drag]) async {
      final value = await showGlassMenu<int>(
        context: b,
        anchor: globalRectOf(b),
        drag: drag,
        width: 202,
        entries: [
          MenuBranch(label: '标记颜色', icon: Icons.palette_outlined, entries: _colors(a.color)),
          if (copy.isNotEmpty) const MenuItem(value: -1, label: '复制文字', icon: Icons.copy_rounded),
          const MenuDivider(),
          const MenuItem(value: -2, label: '删除批注', icon: Icons.delete_outline, destructive: true),
        ],
      );
      if (!context.mounted || value == null) return;
      if (value >= 0) {
        onColor(AnnotationColors.swatches[value]);
      } else if (value == -1) {
        onCopy(copy);
      } else {
        onDelete();
      }
    }

    return LiquidGlass(
      borderRadius: 20,
      variant: GlassVariant.thick,
      shadow: GlassShadow.menu,
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.fromLTRB(14, 4, 8, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(shape: BoxShape.circle, color: a.color),
                  child: const SizedBox.square(dimension: 9),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    '$title · 第 ${a.pageNumber} 页',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.labelMedium,
                  ),
                ),
                IconButton(tooltip: '关闭预览', iconSize: 17, onPressed: onClose, icon: const Icon(Icons.close_rounded)),
              ],
            ),
            if (note.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 8, bottom: 6),
                child: Text(
                  note,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            if (quote.isNotEmpty && quote != note)
              Container(
                decoration: BoxDecoration(
                  border: Border(left: BorderSide(color: a.color, width: 2)),
                ),
                padding: const EdgeInsets.only(left: 9, right: 8),
                child: Text(
                  quote,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: onEdit,
                      child: Text(note.isEmpty ? '写批注' : '编辑', maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ),
                MenuIconButton(icon: Icons.more_horiz_rounded, label: '批注选项', onMenu: more),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Size the child first so a long comment, large text or keyboard can flip the
/// preview to the other side of the selection without crossing the reading pane.
class AnnotationPopupLayout extends SingleChildLayoutDelegate {
  const AnnotationPopupLayout(this.anchor, this.viewport, this.maxWidth);
  final Rect anchor, viewport;
  final double maxWidth;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(maxWidth: math.min(viewport.width, maxWidth), maxHeight: viewport.height);
  @override
  Offset getPositionForChild(Size size, Size childSize) {
    const gap = 8.0;
    final above = anchor.top - viewport.top - gap;
    final below = viewport.bottom - anchor.bottom - gap;
    final y = above >= childSize.height || (below < childSize.height && above > below)
        ? anchor.top - gap - childSize.height
        : anchor.bottom + gap;
    return Offset(
      (anchor.center.dx - childSize.width / 2).clamp(
        viewport.left,
        math.max(viewport.left, viewport.right - childSize.width),
      ),
      y.clamp(viewport.top, math.max(viewport.top, viewport.bottom - childSize.height)),
    );
  }

  @override
  bool shouldRelayout(AnnotationPopupLayout old) =>
      old.anchor != anchor || old.viewport != viewport || old.maxWidth != maxWidth;
}

/// Hosts a floating reader toolbar ([TextSelectionActions] / [AnnotationPreview])
/// with matching Liquid Glass spring entrance AND smooth exit animations.
class AnimatedFloatingToolbar extends StatefulWidget {
  const AnimatedFloatingToolbar({
    super.key,
    required this.visible,
    required this.contentKey,
    required this.child,
    this.anchor,
    this.area,
    this.maxWidth = 310,
  });

  final bool visible;
  final Object? contentKey;
  final Widget? child;
  final Rect? anchor;
  final Rect? area;
  final double maxWidth;

  @override
  State<AnimatedFloatingToolbar> createState() => _AnimatedFloatingToolbarState();
}

class _AnimatedFloatingToolbarState extends State<AnimatedFloatingToolbar>
    with SingleTickerProviderStateMixin {
  static final _dismissSpring = SpringSpec.duration(220);

  late final LiquidMotion _motion = LiquidMotion(vsync: this);
  late final SpringValue _show = _motion.spring(0, spec: LiquidSprings.droplet, epsilon: 0.002);

  Widget? _retainedChild;
  Rect? _retainedAnchor;
  Rect? _retainedArea;
  double _retainedMaxWidth = 310;
  Object? _activeKey;

  bool get _effectiveVisible =>
      widget.visible &&
      widget.child != null &&
      widget.anchor != null &&
      widget.area != null &&
      !widget.area!.isEmpty &&
      widget.anchor!.overlaps(widget.area!);

  @override
  void initState() {
    super.initState();
    _sync(initial: true);
  }

  @override
  void didUpdateWidget(covariant AnimatedFloatingToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync(initial: false);
  }

  void _sync({required bool initial}) {
    final show = _effectiveVisible;
    final reduced = !initial && mounted && Motion.reduced(context);
    if (show) {
      final keyChanged = _activeKey != widget.contentKey;
      _activeKey = widget.contentKey;
      _retainedChild = widget.child;
      _retainedAnchor = widget.anchor!.intersect(widget.area!);
      _retainedArea = widget.area!;
      _retainedMaxWidth = widget.maxWidth;
      if (initial) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_effectiveVisible) return;
          _show.animateTo(1, LiquidSprings.droplet);
          _motion
            ..reduceMotion = Motion.reduced(context)
            ..kick();
        });
      } else {
        if (keyChanged && _show.value < 0.05) {
          _show.jumpTo(0);
        }
        if (_show.target != 1 || keyChanged) {
          _show.animateTo(1, LiquidSprings.droplet);
          _motion
            ..reduceMotion = reduced
            ..kick();
        }
      }
    } else if (_show.target != 0 || _show.value > 0.005) {
      _activeKey = null;
      _show.animateTo(0, _dismissSpring);
      _motion
        ..reduceMotion = reduced
        ..kick();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currentlyVisible = _effectiveVisible;
    return AnimatedBuilder(
      animation: _motion,
      builder: (context, _) {
        final v = _show.value;
        final o = v.clamp(0.0, 1.0);
        final content = currentlyVisible ? widget.child : _retainedChild;
        final anchor = currentlyVisible ? widget.anchor!.intersect(widget.area!) : _retainedAnchor;
        final area = currentlyVisible ? widget.area : _retainedArea;
        final maxW = currentlyVisible ? widget.maxWidth : _retainedMaxWidth;
        if (content == null || anchor == null || area == null || (!currentlyVisible && o <= 0.008)) {
          if (!currentlyVisible && o <= 0.008) _retainedChild = null;
          return const SizedBox.shrink();
        }
        final above = anchor.top - area.top >= area.bottom - anchor.bottom;
        return CustomSingleChildLayout(
          delegate: AnnotationPopupLayout(anchor, area, maxW),
          child: IgnorePointer(
            ignoring: !currentlyVisible,
            child: Opacity(
              opacity: o,
              child: Transform.translate(
                offset: Offset(0, (1 - o) * (above ? 7.0 : -7.0)),
                child: Transform.scale(
                  scale: 0.84 + 0.16 * v,
                  alignment: above ? Alignment.bottomCenter : Alignment.topCenter,
                  child: content,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
