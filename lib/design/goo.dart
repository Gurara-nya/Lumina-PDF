import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// One rounded slab of a fused glass body, in the painter's local space.
@immutable
class GlassPill {
  const GlassPill(this.rect, this.radius);

  /// A pill whose ends are fully round.
  GlassPill.capsule(this.rect) : radius = rect.shortestSide / 2;

  final Rect rect;
  final double radius;

  double get effectiveRadius => math.max(0, math.min(radius, rect.shortestSide / 2));

  GlassPill shift(Offset offset) => GlassPill(rect.shift(offset), radius);

  @override
  bool operator ==(Object other) => other is GlassPill && other.rect == rect && other.radius == radius;

  @override
  int get hashCode => Object.hash(rect, radius);

  @override
  String toString() => 'GlassPill($rect, r=$radius)';
}

/// The smooth union ("goo") of up to six pills.
///
/// Pills are folded in order: pill `i` melts into everything before it with
/// a smooth minimum of reach `blends[i]` (logical px; `blends[0]` is unused).
/// Where two pills come within that reach a neck of glass grows between them,
/// exactly as the refraction shader sees it, so the outline, the bevel and the
/// lensing always agree.
class GooShape {
  GooShape(List<GlassPill> pills, {List<double>? blends})
    : assert(pills.isNotEmpty && pills.length <= maxPills),
      pills = List.unmodifiable(pills),
      blends = List.unmodifiable([
        for (var i = 0; i < pills.length; i++) (blends != null && i < blends.length) ? math.max(0.0, blends[i]) : 0.0,
      ]);

  /// A single rounded rectangle.
  GooShape.single(Rect rect, double radius) : this([GlassPill(rect, radius)]);

  static const int maxPills = 6;

  final List<GlassPill> pills;
  final List<double> blends;

  Path? _path;
  Rect? _bounds;
  bool? _fused;

  /// The union of the pills' rectangles, grown by the widest neck.
  Rect get bounds {
    final cached = _bounds;
    if (cached != null) return cached;
    var b = pills.first.rect;
    for (final p in pills.skip(1)) {
      b = b.expandToInclude(p.rect);
    }
    final grow = blends.fold<double>(0, math.max) * 0.25;
    return _bounds = b.inflate(grow);
  }

  /// Whether any two pills are close enough to melt into one another.
  bool get fused => _fused ??= _computeFused();

  bool _computeFused() {
    for (var j = 1; j < pills.length; j++) {
      final b = pills[j].rect;
      for (var i = 0; i < j; i++) {
        final a = pills[i].rect;
        final dx = math.max(0.0, math.max(a.left - b.right, b.left - a.right));
        final dy = math.max(0.0, math.max(a.top - b.bottom, b.top - a.bottom));
        if (math.sqrt(dx * dx + dy * dy) < blends[j] + 0.5) return true;
      }
    }
    return false;
  }

  /// Signed distance to the fused outline (negative inside).
  double distance(double x, double y) {
    var d = _pillDistance(pills[0], x, y);
    for (var i = 1; i < pills.length; i++) {
      d = smoothMin(d, _pillDistance(pills[i], x, y), blends[i]);
    }
    return d;
  }

  static double _pillDistance(GlassPill p, double x, double y) {
    final hx = math.max(p.rect.width / 2, 0.5);
    final hy = math.max(p.rect.height / 2, 0.5);
    final r = math.max(0.0, math.min(p.radius, math.min(hx, hy)));
    final qx = (x - p.rect.left - hx).abs() - hx + r;
    final qy = (y - p.rect.top - hy).abs() - hy + r;
    final ox = qx > 0 ? qx : 0.0;
    final oy = qy > 0 ? qy : 0.0;
    return math.sqrt(ox * ox + oy * oy) + math.min(math.max(qx, qy), 0.0) - r;
  }

  /// Polynomial smooth minimum, identical to the shader's `smin`.
  static double smoothMin(double a, double b, double k) {
    if (k <= 1e-4) return math.min(a, b);
    final h = (0.5 + 0.5 * (b - a) / k).clamp(0.0, 1.0);
    return b + (a - b) * h - k * h * (1 - h);
  }

  /// The outline as a path (even-odd, so it also works as a clip with holes).
  Path get path => _path ??= _buildPath();

  Path _buildPath() {
    if (!fused) {
      final path = Path()..fillType = PathFillType.evenOdd;
      for (final p in pills) {
        path.addRRect(RRect.fromRectAndRadius(p.rect, Radius.circular(p.effectiveRadius)));
      }
      return path;
    }
    return _march();
  }

  /// Marching squares over the distance field, linked into closed loops and
  /// smoothed with quadratic segments through the edge midpoints.
  Path _march() {
    final b = bounds;
    final cell = (math.max(b.width, b.height) / 140).clamp(0.9, 2.5);
    final pad = cell * 2;
    final x0 = b.left - pad;
    final y0 = b.top - pad;
    final nx = ((b.width + pad * 2) / cell).ceil() + 1;
    final ny = ((b.height + pad * 2) / cell).ceil() + 1;
    final v = Float64List(nx * ny);
    for (var j = 0; j < ny; j++) {
      final y = y0 + j * cell;
      final row = j * nx;
      for (var i = 0; i < nx; i++) {
        v[row + i] = distance(x0 + i * cell, y);
      }
    }

    final edgeSeg0 = Int32List(nx * ny * 2)..fillRange(0, nx * ny * 2, -1);
    final edgeSeg1 = Int32List(nx * ny * 2)..fillRange(0, nx * ny * 2, -1);
    final segA = <int>[];
    final segB = <int>[];
    void add(int ea, int eb) {
      final s = segA.length;
      segA.add(ea);
      segB.add(eb);
      if (edgeSeg0[ea] < 0) {
        edgeSeg0[ea] = s;
      } else {
        edgeSeg1[ea] = s;
      }
      if (edgeSeg0[eb] < 0) {
        edgeSeg0[eb] = s;
      } else {
        edgeSeg1[eb] = s;
      }
    }

    for (var j = 0; j < ny - 1; j++) {
      for (var i = 0; i < nx - 1; i++) {
        final k = j * nx + i;
        final tl = v[k], tr = v[k + 1], br = v[k + nx + 1], bl = v[k + nx];
        final code = (tl < 0 ? 8 : 0) | (tr < 0 ? 4 : 0) | (br < 0 ? 2 : 0) | (bl < 0 ? 1 : 0);
        if (code == 0 || code == 15) continue;
        final t = k * 2; // top: (i,j)-(i+1,j)
        final bo = (k + nx) * 2; // bottom: (i,j+1)-(i+1,j+1)
        final l = k * 2 + 1; // left: (i,j)-(i,j+1)
        final r = (k + 1) * 2 + 1; // right: (i+1,j)-(i+1,j+1)
        switch (code) {
          case 1 || 14:
            add(l, bo);
          case 2 || 13:
            add(bo, r);
          case 3 || 12:
            add(l, r);
          case 4 || 11:
            add(t, r);
          case 6 || 9:
            add(t, bo);
          case 7 || 8:
            add(t, l);
          case 5:
            if ((tl + tr + br + bl) < 0) {
              add(t, l);
              add(r, bo);
            } else {
              add(t, r);
              add(l, bo);
            }
          case 10:
            if ((tl + tr + br + bl) < 0) {
              add(t, r);
              add(l, bo);
            } else {
              add(t, l);
              add(r, bo);
            }
        }
      }
    }

    Offset point(int e) {
      final k = e >> 1;
      final i = k % nx;
      final j = k ~/ nx;
      final a = v[k];
      if (e & 1 == 0) {
        final t = a / (a - v[k + 1]);
        return Offset(x0 + (i + t) * cell, y0 + j * cell);
      }
      final t = a / (a - v[k + nx]);
      return Offset(x0 + i * cell, y0 + (j + t) * cell);
    }

    final path = Path()..fillType = PathFillType.evenOdd;
    final visited = Uint8List(segA.length);
    for (var s0 = 0; s0 < segA.length; s0++) {
      if (visited[s0] == 1) continue;
      visited[s0] = 1;
      final start = segA[s0];
      var current = segB[s0];
      var s = s0;
      final pts = <Offset>[point(start), point(current)];
      while (true) {
        final a = edgeSeg0[current];
        final next = a == s ? edgeSeg1[current] : a;
        if (next < 0 || visited[next] == 1) break;
        visited[next] = 1;
        current = segA[next] == current ? segB[next] : segA[next];
        s = next;
        pts.add(point(current));
      }
      if (current == start && pts.length > 2) pts.removeLast();
      _addLoop(path, pts);
    }
    return path;
  }

  static void _addLoop(Path path, List<Offset> pts) {
    final n = pts.length;
    if (n < 3) return;
    Offset mid(int a, int b) => Offset((pts[a % n].dx + pts[b % n].dx) / 2, (pts[a % n].dy + pts[b % n].dy) / 2);
    final first = mid(0, 1);
    path.moveTo(first.dx, first.dy);
    for (var k = 1; k <= n; k++) {
      final p = pts[k % n];
      final m = mid(k, k + 1);
      path.quadraticBezierTo(p.dx, p.dy, m.dx, m.dy);
    }
    path.close();
  }

  @override
  bool operator ==(Object other) =>
      other is GooShape && listEquals(other.pills, pills) && listEquals(other.blends, blends);

  @override
  int get hashCode => Object.hash(Object.hashAll(pills), Object.hashAll(blends));
}

/// Stretches [rect] towards [pull] like a drop of liquid tugged by a finger:
/// the leading edge follows furthest, the trailing edge a little, and the
/// drop thins across the pull so it seems to keep its volume.
Rect stretchRect(Rect rect, Offset pull) {
  if (pull == Offset.zero) return rect;
  final px = pull.dx, py = pull.dy;
  var left = rect.left, right = rect.right, top = rect.top, bottom = rect.bottom;
  if (px > 0) {
    right += px * 0.9;
    left += px * 0.3;
  } else {
    left += px * 0.9;
    right += px * 0.3;
  }
  if (py > 0) {
    bottom += py * 0.9;
    top += py * 0.3;
  } else {
    top += py * 0.9;
    bottom += py * 0.3;
  }
  final thinX = 1 - 0.45 * py.abs() / (rect.height + py.abs());
  final thinY = 1 - 0.45 * px.abs() / (rect.width + px.abs());
  return Rect.fromCenter(
    center: Offset((left + right) / 2, (top + bottom) / 2),
    width: (right - left) * thinX,
    height: (bottom - top) * thinY,
  );
}
