import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/goo.dart';
import 'package:lumina_pdf/design/motion.dart';

void main() {
  group('GooShape', () {
    test('a single pill is its rounded rectangle', () {
      final shape = GooShape.single(const Rect.fromLTWH(10, 20, 100, 40), 20);
      expect(shape.fused, isFalse);
      final b = shape.path.getBounds();
      expect(b.left, closeTo(10, 0.01));
      expect(b.top, closeTo(20, 0.01));
      expect(b.width, closeTo(100, 0.01));
      expect(b.height, closeTo(40, 0.01));
      expect(shape.distance(60, 40), lessThan(0));
      expect(shape.distance(5, 40), greaterThan(0));
    });

    test('distant pills stay apart; close ones grow a neck', () {
      const a = Rect.fromLTWH(0, 0, 44, 44);
      const b = Rect.fromLTWH(52, 0, 44, 44); // 8 px gap
      final apart = GooShape([GlassPill.capsule(a), GlassPill.capsule(b)]);
      expect(apart.fused, isFalse);
      expect(apart.path.contains(const Offset(48, 22)), isFalse);

      final melted = GooShape([GlassPill.capsule(a), GlassPill.capsule(b)], blends: [0, 20]);
      expect(melted.fused, isTrue);
      // The gap's centre is now inside the glass: a liquid bridge.
      expect(melted.distance(48, 22), lessThan(0));
      expect(melted.path.contains(const Offset(48, 22)), isTrue);
      // Both drops are still inside, and the outline did not swallow the corners.
      expect(melted.path.contains(const Offset(22, 22)), isTrue);
      expect(melted.path.contains(const Offset(74, 22)), isTrue);
      expect(melted.path.contains(const Offset(48, 1)), isFalse);
    });

    test('the traced outline matches the distance field', () {
      final shape = GooShape(
        [
          GlassPill.capsule(const Rect.fromLTWH(0, 10, 60, 30)),
          GlassPill(const Rect.fromLTWH(40, 0, 50, 50), 18),
          GlassPill.capsule(const Rect.fromLTWH(100, 15, 30, 20)),
        ],
        blends: [0, 12, 16],
      );
      final path = shape.path;
      for (var y = -4.0; y <= 54; y += 3.1) {
        for (var x = -4.0; x <= 134; x += 3.7) {
          final d = shape.distance(x, y);
          if (d.abs() < 1.5) continue; // too close to the edge to judge
          expect(path.contains(Offset(x, y)), d < 0, reason: 'at ($x, $y) d=$d');
        }
      }
    });

    test('smooth minimum reduces to min without blend', () {
      expect(GooShape.smoothMin(3, 5, 0), 3);
      expect(GooShape.smoothMin(3, 3, 8), lessThan(3));
      expect(GooShape.smoothMin(-10, 30, 8), -10);
    });

    test('equality follows geometry', () {
      final a = GooShape([GlassPill.capsule(const Rect.fromLTWH(0, 0, 40, 20))], blends: [0]);
      final b = GooShape([GlassPill.capsule(const Rect.fromLTWH(0, 0, 40, 20))]);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });
  });

  group('SpringValue', () {
    test('settles on its target and keeps velocity when retargeted', () {
      final s = SpringValue(0, spec: SpringSpec.duration(300, bounce: 0.2));
      s.animateTo(1);
      for (var i = 0; i < 12; i++) {
        s.step(1 / 60);
      }
      final midVelocity = s.velocity;
      expect(midVelocity, isNot(0));
      s.animateTo(2); // retarget mid-flight: no jump
      final before = s.value;
      s.step(1 / 60);
      expect((s.value - before).abs(), lessThan(0.2));
      for (var i = 0; i < 240; i++) {
        s.step(1 / 60);
      }
      expect(s.isSettled, isTrue);
      expect(s.value, 2);
    });

    test('a bouncy spring overshoots, a critical one does not', () {
      double peak(SpringSpec spec) {
        final s = SpringValue(0, spec: spec)..animateTo(1);
        var m = 0.0;
        for (var i = 0; i < 240; i++) {
          s.step(1 / 120);
          if (s.value > m) m = s.value;
        }
        return m;
      }

      expect(peak(LiquidSprings.jelly), greaterThan(1.1));
      expect(peak(SpringSpec.duration(300)), lessThanOrEqualTo(1.0005));
    });

    test('rubber band resists more the further it is pulled', () {
      expect(rubberBand(0, 10), 0);
      final a = rubberBand(5, 10), b = rubberBand(50, 10), c = rubberBand(5000, 10);
      expect(a, greaterThan(0));
      expect(b, greaterThan(a));
      expect(c, lessThan(10));
      expect(rubberBand(-50, 10), -b);
    });
  });
}
