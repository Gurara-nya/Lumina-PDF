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

/// Every pill of a glass body, in global coordinates.
List<Rect> _pills(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  final m = box.getTransformTo(null);
  return [for (final p in tester.widget<GooGlass>(finder).shape.pills) MatrixUtils.transformRect(m, p.rect)];
}

void _near(Rect actual, Rect expected, double tolerance) {
  expect((actual.topLeft - expected.topLeft).distance, lessThanOrEqualTo(tolerance));
  expect((actual.bottomRight - expected.bottomRight).distance, lessThanOrEqualTo(tolerance));
}

void main() {
  testWidgets('a button group turns into its menu and the menu melts back into it', (tester) async {
    final left = ValueNotifier(70.0);
    late BuildContext from;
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
                          showGlassMenu<String>(
                            context: c,
                            anchor: globalRectOf(c),
                            entries: const [
                              MenuItem(value: 'x', label: 'Action'),
                              MenuItem(value: 'y', label: 'Another'),
                              MenuItem(value: 'z', label: 'Third'),
                            ],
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
    final source = find.byType(MenuSource);
    final group = tester.getRect(source);
    await tester.tap(find.byTooltip('open'));
    // The menu starts at the live control after its glyph has been captured.
    await tester.pump();
    final surface = find.byKey(const ValueKey('menu morph surface'));
    expect(surface, findsNothing);
    await tester.pump();
    expect(tester.state<MenuSourceState>(source).hidden, isFalse);
    final first = _pills(tester, surface);
    expect(first, hasLength(2), reason: 'a drop shaped like the group melts into a seed of the menu');
    final drop = first[1], seed = first[0];
    expect((drop.center - group.center).distance, lessThan(2));
    expect(drop.width, inInclusiveRange(group.width * .85, group.width * 1.02));
    expect(seed.width, lessThan(group.height), reason: 'the menu grows out of a seed inside the control');
    expect((seed.center - group.center).distance, lessThan(12));

    var widest = 0.0;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final pills = _pills(tester, surface);
      widest = widest > pills.first.width ? widest : pills.first.width;
    }
    await tester.pumpAndSettle();
    expect(tester.state<MenuSourceState>(source).hidden, isTrue);
    final card = _glassRect(tester, surface);
    expect(card.width, 248);
    expect(widest, greaterThan(card.width + 2), reason: 'the glass swells past its size and settles');
    expect(card.contains(group.center), isTrue, reason: 'the menu opens over the group it came from');
    expect(card.top, closeTo(group.top - 8, .01));

    Navigator.of(from).pop();
    await tester.pump();
    _near(_pills(tester, surface).first, card, .5);
    left.value = 94;
    await tester.pump();
    List<Rect> last = const [];
    for (var i = 0; i < 400; i++) {
      await tester.pump(const Duration(milliseconds: 4));
      if (surface.evaluate().isEmpty) break;
      last = _pills(tester, surface);
    }
    expect(surface, findsNothing);
    final moved = group.shift(const Offset(24, 0));
    _near(last.last, moved, 1.5);
    expect(tester.state<MenuSourceState>(source).hidden, isFalse, reason: 'the real group is back in its place');
    await tester.pumpWidget(const SizedBox.shrink());
    left.dispose();
  });

  for (final reduced in [false, true]) {
    testWidgets('one action returns to its shared row (reduced motion $reduced)', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
            child: child!,
          ),
          home: Scaffold(
            body: Center(
              child: GlassActionRow(
                size: 44,
                items: [
                  GlassGroupItem(icon: Icons.search, onPressed: () {}),
                  GlassGroupItem(
                    icon: Icons.more_horiz,
                    tooltip: 'open',
                    onMenu: (anchor, [drag]) {
                      showGlassMenu<int>(
                        context: anchor,
                        anchor: globalRectOf(anchor),
                        drag: drag,
                        entries: const [MenuItem(value: 1, label: 'Action')],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final row = find.descendant(of: find.byType(GlassActionRow), matching: find.byType(GooGlass));
      final home = _pills(tester, row);
      final surface = find.byKey(const ValueKey('menu morph surface'));
      await tester.tap(find.byTooltip('open'));
      await tester.pumpAndSettle();
      expect(_pills(tester, row), [home.first]);
      await tester.tapAt(const Offset(8, 8));
      await tester.pump();
      if (!reduced) {
        var intermediate = false;
        for (var i = 0; i < 120; i++) {
          await tester.pump(const Duration(milliseconds: 4));
          final pills = _pills(tester, row);
          expect(pills.first, home.first);
          if (pills.length == 2 && pills.last.width < home.last.width) {
            expect(pills.last.center, home.last.center);
            intermediate = true;
          }
          if (intermediate && pills.last == home.last) break;
        }
        expect(intermediate, isTrue);
        expect(surface, findsOneWidget);
      }
      expect(_pills(tester, row), home);
      // The button can open again as soon as its glass has returned, including
      // while the old route is finishing its last transparent frames.
      await tester.tap(find.byTooltip('open'));
      await tester.pumpAndSettle();
      expect(surface, findsOneWidget);
      await tester.tap(find.text('Action'));
      await tester.pumpAndSettle();
      expect(surface, findsNothing);
      expect(_pills(tester, row), home);
    });
  }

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
