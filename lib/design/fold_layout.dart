import 'dart:math' as math;
import 'dart:ui' show DisplayFeatureState, DisplayFeatureType;

import 'package:material_ui/material_ui.dart';

/// Logical regions of one application window. A flat, unobstructed crease
/// remains one canvas. A separating fold or a physical hinge forms panes.
class FoldPanes {
  FoldPanes._(this.window, this.primary, this.companion, this.regions, this.tabletop);
  final Rect window, primary;
  final Rect? companion;
  final List<Rect> regions;
  final bool tabletop;

  factory FoldPanes.from(MediaQueryData media, {Size? available}) {
    final size = available == null
        ? media.size
        : Size(math.min(available.width, media.size.width), math.min(available.height, media.size.height));
    final window = Offset.zero & size;
    final dividers = <Rect>[];
    for (final feature in media.displayFeatures) {
      if (feature.type != DisplayFeatureType.hinge && feature.type != DisplayFeatureType.fold) continue;
      final b = feature.bounds;
      if (b.shortestSide <= 0 &&
          feature.state != DisplayFeatureState.postureHalfOpened &&
          feature.type != DisplayFeatureType.hinge) {
        continue;
      }
      if (b.height > b.width &&
          b.top <= media.viewPadding.top + 1 &&
          b.bottom >= size.height - media.viewPadding.bottom - 1 &&
          b.left > 0 &&
          b.right < size.width) {
        dividers.add(Rect.fromLTRB(b.left, 0, b.right, size.height));
      } else if (b.width > b.height &&
          b.left <= media.viewPadding.left + 1 &&
          b.right >= size.width - media.viewPadding.right - 1 &&
          b.top > 0 &&
          b.bottom < size.height) {
        dividers.add(Rect.fromLTRB(0, b.top, size.width, b.bottom));
      }
    }
    final regions = DisplayFeatureSubScreen.subScreensInBounds(window, dividers).where((r) => !r.isEmpty).toList()
      ..sort((a, b) {
        final y = a.top.compareTo(b.top);
        return y != 0 ? y : a.left.compareTo(b.left);
      });
    if (regions.length < 2) return FoldPanes._(window, window, null, [window], false);
    final usable = regions.where((r) => r.width >= 248 && r.height >= 156).toList();
    final primary = usable.isNotEmpty ? usable.first : regions.reduce((a, b) => a.size.area >= b.size.area ? a : b);
    final companion = usable.where((r) => r != primary).firstOrNull;
    return FoldPanes._(window, primary, companion, regions, companion != null && companion.top >= primary.bottom);
  }

  Rect near(Offset? point) {
    if (point == null) return primary;
    double distance(Rect r) =>
        (point - Offset(point.dx.clamp(r.left, r.right), point.dy.clamp(r.top, r.bottom))).distanceSquared;
    return regions.reduce((a, b) => distance(a) <= distance(b) ? a : b);
  }
}

extension on Size {
  double get area => width * height;
}

typedef FoldPaneBuilder = Widget Function(BuildContext context, FoldPanes layout);

/// Keeps the primary element in the same tree slot through posture changes.
class FoldWorkspace extends StatelessWidget {
  const FoldWorkspace({super.key, required this.primary, this.companion});
  final FoldPaneBuilder primary;
  final FoldPaneBuilder? companion;
  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, limits) {
        final layout = FoldPanes.from(media, available: limits.biggest);
        Widget pane(String id, Rect rect, FoldPaneBuilder build) => Positioned.fromRect(
          key: ValueKey(id),
          rect: rect,
          child: ClipRect(
            clipBehavior: layout.regions.length > 1 ? Clip.hardEdge : Clip.none,
            child: MediaQuery(
              data: media.removeDisplayFeatures(rect).copyWith(size: rect.size),
              child: Builder(builder: (context) => build(context, layout)),
            ),
          ),
        );
        return Stack(
          children: [
            pane('primary pane', layout.primary, primary),
            if (companion != null && layout.companion != null) pane('companion pane', layout.companion!, companion!),
          ],
        );
      },
    );
  }
}

/// Constrains a root-overlay route to the display region of its invoker.
class FoldOverlay extends StatelessWidget {
  const FoldOverlay({super.key, this.anchor, required this.builder});
  final Offset? anchor;
  final Widget Function(BuildContext, Rect region) builder;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final panes = FoldPanes.from(media);
    final region = panes.near(anchor);
    return Stack(
      children: [
        Positioned.fromRect(
          rect: region,
          child: ClipRect(
            clipBehavior: panes.regions.length > 1 ? Clip.hardEdge : Clip.none,
            child: MediaQuery(
              data: media.removeDisplayFeatures(region).copyWith(size: region.size),
              child: Builder(builder: (context) => builder(context, region)),
            ),
          ),
        ),
      ],
    );
  }
}
