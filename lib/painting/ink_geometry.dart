import 'dart:math' as math;
import 'dart:ui';

/// Geometry shared by the on-screen ink painter and the PDF appearance writer,
/// so a stroke looks the same in Lumina and in any other PDF reader.
abstract final class InkGeometry {
  /// Light streamlining that removes jitter without lagging the pen.
  static List<Offset> smooth(List<Offset> pts, {double factor = 0.55}) {
    if (pts.length < 3) return pts;
    final out = <Offset>[pts.first];
    var prev = pts.first;
    for (var i = 1; i < pts.length - 1; i++) {
      prev = Offset.lerp(prev, pts[i], factor)!;
      out.add(prev);
    }
    out.add(pts.last);
    return out;
  }

  /// Builds a closed outline for a variable-width stroke.
  ///
  /// [radii] holds the half-width at each point. Ends are capped with
  /// half-circles so the shape reads like a real pen nib.
  static List<Offset> outline(List<Offset> pts, List<double> radii) {
    final n = pts.length;
    if (n == 0) return const [];
    if (n == 1) return _circle(pts.first, radii.first, 14);
    final left = <Offset>[];
    final right = <Offset>[];
    for (var i = 0; i < n; i++) {
      final a = pts[math.max(0, i - 1)];
      final b = pts[math.min(n - 1, i + 1)];
      var d = b - a;
      final len = d.distance;
      d = len > 1e-9 ? d / len : const Offset(1, 0);
      final normal = Offset(-d.dy, d.dx);
      left.add(pts[i] + normal * radii[i]);
      right.add(pts[i] - normal * radii[i]);
    }
    final out = <Offset>[...left];
    out.addAll(_cap(pts.last, pts[n - 2], radii.last));
    out.addAll(right.reversed);
    out.addAll(_cap(pts.first, pts[1], radii.first));
    return out;
  }

  static List<Offset> _cap(Offset tip, Offset from, double r) {
    final d = tip - from;
    final angle = math.atan2(d.dy, d.dx);
    const steps = 8;
    return [
      for (var k = 1; k < steps; k++)
        tip + Offset(math.cos(angle + math.pi / 2 - math.pi * k / steps), math.sin(angle + math.pi / 2 - math.pi * k / steps)) * r,
    ];
  }

  static List<Offset> _circle(Offset c, double r, int steps) => [
    for (var k = 0; k < steps; k++) c + Offset(math.cos(2 * math.pi * k / steps), math.sin(2 * math.pi * k / steps)) * r,
  ];

  /// Pressure → half-width, keeping light strokes visible.
  static double radiusFor(double baseWidth, double pressure) =>
      baseWidth / 2 * (0.32 + 0.68 * pressure.clamp(0.0, 1.0));
}
