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
  testWidgets('dismissing a partly open menu preserves the frame at reversal', (tester) async {
    final host = await _host(tester);
    showGlassMenu<String>(context: host, anchor: const Rect.fromLTWH(40, 40, 44, 44), entries: _entries);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 28));
    final rect = _glassRect(tester, _surface);
    double shadow() => tester.widget<GooGlass>(_surface).shadowOpacity;
    double opacity() =>
        tester.widget<Opacity>(find.ancestor(of: _surface, matching: find.byType(Opacity)).first).opacity;
    final beforeShadow = shadow(), beforeOpacity = opacity();
    expect(beforeShadow, inExclusiveRange(0, 1));
    Navigator.of(host).pop();
    await tester.pump();
    expect(_glassRect(tester, _surface), rect);
    expect(shadow(), closeTo(beforeShadow, .001));
    expect(opacity(), closeTo(beforeOpacity, .001));
    await tester.pumpAndSettle();
    expect(_surface, findsNothing);
  });

  testWidgets('a menu beside a plain anchor grows out of it like a drop and settles', (tester) async {
    final host = await _host(tester);
    const anchor = Rect.fromLTWH(40, 40, 44, 44);
    showGlassMenu<String>(context: host, anchor: anchor, entries: _entries);
    await tester.pump();
    final seed = _glassRect(tester, _surface);
    expect(seed.width, lessThan(30), reason: 'the glass starts as a small drop');
    expect(anchor.inflate(2).contains(seed.center), isTrue, reason: 'at the anchor point nearest the menu');
    final frames = <Rect>[];
    final radii = <double>[];
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      frames.add(_glassRect(tester, _surface));
      radii.add(tester.widget<GooGlass>(_surface).shape.pills.single.radius);
    }
    await tester.pumpAndSettle();
    final rest = _glassRect(tester, _surface);
    expect(rest.top, closeTo(anchor.bottom + 8, .01), reason: 'opened below the anchor');
    expect(rest.left, anchor.left);
    final widest = frames.map((r) => r.width).reduce((a, b) => a > b ? a : b);
    expect(widest, greaterThan(rest.width + 2), reason: 'it swells past its size');
    expect(widest, lessThan(rest.width * 1.08), reason: 'and only a little');
    // Round while small, then the corners square off to the menu's.
    expect(radii[1], closeTo(frames[1].shortestSide / 2, .01));
    expect(tester.widget<GooGlass>(_surface).shape.pills.single.radius, 22);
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
