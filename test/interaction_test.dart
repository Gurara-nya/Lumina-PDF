import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/controls.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/navigation.dart';
import 'package:lumina_pdf/design/overlays.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/design/colors.dart';
import 'package:material_ui/material_ui.dart';

Widget _app(Widget child) {
  final theme = buildLuminaTheme(brightness: Brightness.light, seed: AccentPreset.values.first.color);
  return MaterialApp(
    theme: theme,
    home: GlassTheme(
      data: GlassThemeData.fromScheme(theme.colorScheme, opaqueColor: theme.colorScheme.surfaceContainerHigh),
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  group('stretchRect', () {
    test('pulls the leading edge furthest and thins across the pull', () {
      const r = Rect.fromLTWH(0, 0, 44, 44);
      final s = stretchRect(r, const Offset(10, 0));
      expect(s.right - r.right, greaterThan(s.left - r.left));
      expect(s.width, greaterThan(r.width));
      expect(s.height, lessThan(r.height));
      expect(stretchRect(r, Offset.zero), r);
      final up = stretchRect(r, const Offset(0, -10));
      expect(r.top - up.top, greaterThan(r.bottom - up.bottom));
    });
  });

  testWidgets('a glass button still clicks after a short tug, not after a long one', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_app(GlassButton(icon: Icons.add, size: 44, onPressed: () => taps++)));
    final center = tester.getCenter(find.byType(GlassButton));

    var g = await tester.startGesture(center, kind: PointerDeviceKind.touch);
    await g.moveBy(const Offset(30, 0));
    await tester.pump(const Duration(milliseconds: 50));
    await g.up();
    await tester.pumpAndSettle();
    expect(taps, 1);

    g = await tester.startGesture(center, kind: PointerDeviceKind.touch);
    await g.moveBy(const Offset(40, 0));
    await g.moveBy(const Offset(40, 0));
    await tester.pump(const Duration(milliseconds: 50));
    await g.up();
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets('the search field pours out of its button group and back', (tester) async {
    var open = false;
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => SizedBox(
            width: 520,
            height: 44,
            child: GlassSearchMorph(
              open: open,
              size: 44,
              leading: const Text('Title'),
              items: [
                GlassGroupItem(icon: Icons.search, tooltip: 'search', onPressed: () => setState(() => open = true)),
                GlassGroupItem(icon: Icons.bookmark_border, onPressed: () {}),
              ],
              field: TextButton(onPressed: () => setState(() => open = false), child: const Text('close')),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Title'), findsOneWidget);
    expect(find.text('close'), findsNothing);

    await tester.tap(find.byTooltip('search'));
    await tester.pumpAndSettle();
    expect(find.text('close'), findsOneWidget);
    expect(find.text('Title'), findsNothing);

    await tester.tap(find.text('close'));
    await tester.pumpAndSettle();
    expect(find.text('Title'), findsOneWidget);
    expect(find.text('close'), findsNothing);
  });

  testWidgets('menus choose the row where a sliding finger lifts', (tester) async {
    int? picked;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              picked = await showGlassMenu<int>(
                context: context,
                anchor: globalRectOf(context),
                entries: const [
                  MenuItem(value: 1, label: 'one'),
                  MenuItem(value: 2, label: 'two'),
                  MenuItem(value: 3, label: 'three'),
                ],
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final g = await tester.startGesture(tester.getCenter(find.text('one')), kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 100));
    await g.moveTo(tester.getCenter(find.text('two')));
    await tester.pump(const Duration(milliseconds: 100));
    await g.moveTo(tester.getCenter(find.text('three')));
    await tester.pump(const Duration(milliseconds: 100));
    await g.up();
    await tester.pumpAndSettle();
    expect(picked, 3);
  });

  testWidgets('a minimized dock pours back out when tapped', (tester) async {
    var minimized = true;
    var selected = 0;
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) => NavigationDock(
            destinations: const [
              NavDestination(icon: Icons.book_outlined, activeIcon: Icons.book, label: 'A'),
              NavDestination(icon: Icons.edit_outlined, activeIcon: Icons.edit, label: 'B'),
              NavDestination(icon: Icons.settings_outlined, activeIcon: Icons.settings, label: 'C'),
            ],
            selectedIndex: selected,
            onSelected: (i) => setState(() => selected = i),
            minimized: minimized,
            onExpand: () => setState(() => minimized = false),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // While minimized the whole drop catches the tap (to pour back out).
    await tester.tap(find.text('A'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(minimized, isFalse);
    expect(selected, 0);
    await tester.tap(find.text('C'));
    await tester.pumpAndSettle();
    expect(selected, 2);
  });
}
