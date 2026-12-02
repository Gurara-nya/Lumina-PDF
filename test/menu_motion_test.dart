import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/overlays.dart';
import 'package:material_ui/material_ui.dart';

Rect _glassRect(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  final pills = tester.widget<GooGlass>(finder).shape.pills;
  return MatrixUtils.transformRect(box.getTransformTo(null), pills.single.rect);
}

final _surface = find.byKey(const ValueKey('menu morph surface'));
final _lens = find.byWidgetPredicate((w) => w is LiquidGlass && w.variant == GlassVariant.selectionLens);

Future<BuildContext> _host(WidgetTester tester) async {
  late BuildContext host;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) {
            host = context;
            return const SizedBox.expand();
          },
        ),
      ),
    ),
  );
  return host;
}

const _entries = [
  MenuItem(value: 'a', label: 'Alpha'),
  MenuItem(value: 'b', label: 'Beta'),
  MenuItem(value: 'c', label: 'Gamma'),
  MenuItem(value: 'd', label: 'Delta'),
];

void main() {
  testWidgets('the far edge of an opening menu leads and overshoots, then settles', (tester) async {
    final host = await _host(tester);
    const anchor = Rect.fromLTWH(40, 40, 44, 44);
    showGlassMenu<String>(context: host, anchor: anchor, entries: _entries);
    await tester.pump();
    expect(_glassRect(tester, _surface), anchor, reason: 'the glass starts as the trigger');
    final frames = <Rect>[];
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      frames.add(_glassRect(tester, _surface));
    }
    await tester.pumpAndSettle();
    final rest = _glassRect(tester, _surface);
    expect(rest.top, closeTo(anchor.bottom + 8, .01));
    // The bottom edge travels furthest: it passes its place and comes back,
    // while the top edge (next to the trigger) only follows.
    final deepest = frames.map((r) => r.bottom).reduce((a, b) => a > b ? a : b);
    expect(deepest, greaterThan(rest.bottom + 1));
    expect(deepest, lessThan(rest.bottom + 18), reason: 'the overshoot stays small');
    final early = frames[5];
    expect((early.bottom - anchor.bottom) / (rest.bottom - anchor.bottom),
        greaterThan((early.top - anchor.top) / (rest.top - anchor.top)));
    expect(frames.every((r) => r.top >= anchor.top - .01), isTrue);
  });

  testWidgets('a finger swells the menu glass, lifts a lens and stretches the glass past its edge', (tester) async {
    final host = await _host(tester);
    String? picked;
    showGlassMenu<String>(context: host, anchor: const Rect.fromLTWH(40, 40, 44, 44), entries: _entries)
        .then((v) => picked = v);
    await tester.pumpAndSettle();
    final rest = _glassRect(tester, _surface);
    expect(_lens, findsNothing);

    final finger = await tester.startGesture(tester.getCenter(find.text('Beta')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final pressed = _glassRect(tester, _surface);
    expect(pressed.width, greaterThan(rest.width + 2), reason: 'the glass swells under the finger');
    expect(_lens, findsOneWidget, reason: 'the row highlight lifts into a lens');

    await finger.moveTo(Offset(rest.center.dx, rest.bottom + 90));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final stretched = _glassRect(tester, _surface);
    expect(stretched.bottom, greaterThan(rest.bottom + 8), reason: 'the glass follows the finger');
    expect(stretched.bottom, lessThan(rest.bottom + 40), reason: 'with rubber-band resistance');

    // Lifting outside the rows picks nothing; the glass springs back.
    await finger.up();
    await tester.pumpAndSettle();
    expect(picked, isNull);
    final settled = _glassRect(tester, _surface);
    expect((settled.topLeft - rest.topLeft).distance, lessThan(.5));
    expect((settled.bottomRight - rest.bottomRight).distance, lessThan(.5));
    expect(_lens, findsNothing);

    await tester.tap(find.text('Gamma'));
    await tester.pumpAndSettle();
    expect(picked, 'c');
    expect(_surface, findsNothing);
  });
}
