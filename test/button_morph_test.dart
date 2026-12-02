import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lumina_pdf/design/controls.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/overlays.dart';

Rect _glassRect(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  final pills = tester.widget<GooGlass>(finder).shape.pills;
  expect(pills.length, 1, reason: 'A detached second silhouette would flash.');
  return MatrixUtils.transformRect(box.getTransformTo(null), pills.single.rect);
}

void _near(Rect actual, Rect expected, double tolerance) {
  expect((actual.topLeft - expected.topLeft).distance, lessThanOrEqualTo(tolerance));
  expect((actual.bottomRight - expected.bottomRight).distance, lessThanOrEqualTo(tolerance));
}

void main() {
  testWidgets('a menu starts at the full pressed group and returns to its live position', (tester) async {
    final left = ValueNotifier(70.0);
    late BuildContext from;
    late Rect source;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ValueListenableBuilder(
                valueListenable: left,
                builder: (_, x, _) => Positioned(
                  left: x,
                  top: 65,
                  child: GlassButtonGroup(
                    size: 44,
                    items: [
                      GlassGroupItem(icon: Icons.search, onPressed: () {}),
                      GlassGroupItem(
                        icon: Icons.more_horiz,
                        tooltip: 'open',
                        onAnchoredPress: (c) {
                          from = c;
                          source = globalRectOf(c);
                          showGlassMenu<String>(
                            context: c,
                            anchor: source,
                            entries: const [MenuItem(value: 'x', label: 'Action')],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final button = find.byType(GooGlass);
    final finger = await tester.startGesture(tester.getCenter(find.byTooltip('open')));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final pressed = _glassRect(tester, button);
    expect(pressed.width, greaterThan(88));
    await finger.up();
    await tester.pump();
    final surface = find.byKey(const ValueKey('menu morph surface'));
    _near(source, pressed, .01);
    _near(_glassRect(tester, surface), source, .01);
    for (var i = 0; i < 7; i++) {
      await tester.pump(const Duration(milliseconds: 12));
      _glassRect(tester, surface);
    }
    final mid = _glassRect(tester, surface);
    Navigator.of(from).pop();
    await tester.pump();
    _near(_glassRect(tester, surface), mid, .25);
    left.value = 94;
    await tester.pump();
    Rect last = mid;
    for (var i = 0; i < 160; i++) {
      await tester.pump(const Duration(milliseconds: 2));
      if (surface.evaluate().isEmpty) break;
      last = _glassRect(tester, surface);
      expect(last.width, greaterThanOrEqualTo(87.9));
    }
    expect(surface, findsNothing);
    _near(last, globalRectOf(from), 2);
    await tester.pumpWidget(const SizedBox.shrink());
    left.dispose();
  });

  testWidgets('search grows and reverses the original capsule without spawning a circle', (tester) async {
    final open = ValueNotifier(false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 420,
              child: ValueListenableBuilder(
                valueListenable: open,
                builder: (_, value, _) => GlassSearchMorph(
                  open: value,
                  size: 44,
                  items: [
                    GlassGroupItem(icon: Icons.search, onPressed: () => open.value = true),
                    GlassGroupItem(icon: Icons.bookmark, onPressed: () {}),
                  ],
                  field: const Text('search field'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final finder = find.byType(GooGlass);
    final start = _glassRect(tester, finder);
    expect(start.width, 88);
    open.value = true;
    await tester.pump();
    _near(_glassRect(tester, finder), start, .01);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 12));
      _glassRect(tester, finder);
    }
    final halfway = _glassRect(tester, finder);
    expect(halfway.width, greaterThan(start.width));
    open.value = false;
    await tester.pump();
    _near(_glassRect(tester, finder), halfway, .01);
    for (var i = 0; i < 85; i++) {
      await tester.pump(const Duration(milliseconds: 12));
      final rect = _glassRect(tester, finder);
      expect(rect.width, greaterThanOrEqualTo(start.width - .01));
      expect(rect.height, closeTo(start.height, .01));
    }
    _near(_glassRect(tester, finder), start, .01);
    await tester.pumpWidget(const SizedBox.shrink());
    open.dispose();
  });
}
