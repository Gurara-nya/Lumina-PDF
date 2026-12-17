import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/controls.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/overlays.dart';
import 'package:material_ui/material_ui.dart';

const items = <MenuEntry<int>>[
  MenuItem(value: 1, label: 'First'),
  MenuBranch(
    label: 'Export',
    icon: Icons.ios_share,
    entries: [
      MenuItem(value: 2, label: 'PDF'),
      MenuItem(value: 3, label: 'Markdown'),
      MenuItem(value: 4, label: 'Disabled', enabled: false),
    ],
  ),
  MenuItem(value: 5, label: 'Last'),
];
Widget host(List<int?> values, {bool folded = false, bool group = false}) => MaterialApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      displayFeatures: [
        if (folded)
          const DisplayFeature(
            bounds: Rect.fromLTWH(275, 0, 18, 600),
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureFlat,
          ),
      ],
    ),
    child: child!,
  ),
  home: Scaffold(
    body: Stack(
      children: [
        Positioned(
          left: 24,
          top: 24,
          child: Builder(
            builder: (context) {
              void open(BuildContext anchor, [GlassMenuDrag? drag]) async {
                final result = await showGlassMenu<int>(
                  context: anchor,
                  anchor: globalRectOf(anchor),
                  entries: items,
                  drag: drag,
                );
                values.add(result);
              }

              if (group) {
                return GlassButtonGroup(
                  items: [
                    GlassGroupItem(icon: Icons.add, onPressed: () {}),
                    GlassGroupItem(icon: Icons.more_horiz, tooltip: 'Open', onMenu: open),
                  ],
                );
              }
              return GlassButton(icon: Icons.more_horiz, tooltip: 'Open', onMenu: open);
            },
          ),
        ),
      ],
    ),
  ),
);
Future<void> settle(WidgetTester t) async {
  await t.pump();
  await t.pumpAndSettle();
}

Future<TestGesture> hold(WidgetTester t) async {
  final g = await t.startGesture(t.getCenter(find.byTooltip('Open')));
  await t.pump(const Duration(milliseconds: 530));
  await settle(t);
  expect(find.text('Export'), findsOneWidget);
  return g;
}

void main() {
  for (final group in [true, false]) {
    testWidgets('removing the screen with a held menu releases the gesture and ticker (group $group)', (t) async {
      final picked = <int?>[];
      await t.pumpWidget(host(picked, group: group));
      final finger = await hold(t);
      await t.pumpWidget(const SizedBox.shrink());
      await finger.cancel();
      await t.pump();
      expect(picked, [null]);
    });
  }

  testWidgets('lifting back on the trigger keeps the last held frame as the menu becomes modal', (t) async {
    await t.pumpWidget(host([]));
    final trigger = t.getCenter(find.byTooltip('Open'));
    final g = await hold(t);
    final surface = find.byKey(const ValueKey('menu morph surface'));
    Rect outline() {
      final box = t.renderObject<RenderBox>(surface);
      return MatrixUtils.transformRect(box.getTransformTo(null), t.widget<GooGlass>(surface).shape.path.getBounds());
    }

    final rest = outline();
    await g.moveTo(t.getCenter(find.text('First')));
    for (var i = 0; i < 14; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.moveTo(trigger);
    await t.pump(const Duration(milliseconds: 12));
    final held = outline();
    expect(held.width, greaterThan(rest.width + 2));
    await g.up();
    await t.pump();
    expect((outline().topLeft - held.topLeft).distance, lessThan(.2));
    expect((outline().bottomRight - held.bottomRight).distance, lessThan(.2));
    await t.pumpAndSettle();
    expect((outline().topLeft - rest.topLeft).distance, lessThan(.2));
  });

  for (final group in [true, false]) {
    testWidgets('one held pointer enters a branch and executes its leaf once (group $group)', (t) async {
      final picked = <int?>[];
      await t.pumpWidget(host(picked, group: group, folded: true));
      final g = await hold(t);
      await g.moveTo(t.getCenter(find.text('Export')));
      await t.pump(const Duration(milliseconds: 220));
      await settle(t);
      expect(find.text('PDF'), findsOneWidget);
      final leaf = t.getCenter(find.text('Markdown'));
      expect(leaf.dx, lessThan(275));
      await g.moveTo(leaf);
      await g.up();
      await settle(t);
      expect(picked, [3]);
      expect(find.text('Export'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('release on trigger stays open and a tapped branch can go back', (t) async {
    final picked = <int?>[];
    await t.pumpWidget(host(picked));
    final g = await hold(t);
    await g.up();
    await settle(t);
    expect(picked, isEmpty);
    await t.tap(find.text('Export'));
    await settle(t);
    expect(find.text('PDF'), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.text('PDF'), findsNothing);
    await t.tap(find.text('First'));
    await settle(t);
    expect(picked, [1]);
  });
  testWidgets('outside release, pointer cancellation and disabled rows never invoke an action', (t) async {
    final picked = <int?>[];
    await t.pumpWidget(host(picked));
    var g = await hold(t);
    await g.moveTo(const Offset(740, 560));
    await g.up();
    await settle(t);
    g = await hold(t);
    await g.cancel();
    await settle(t);
    g = await hold(t);
    await g.moveTo(t.getCenter(find.text('Export')));
    await t.pump(const Duration(milliseconds: 240));
    await settle(t);
    await g.moveTo(t.getCenter(find.text('Disabled')));
    await g.up();
    await settle(t);
    expect(picked, [null, null, null]);
  });
  testWidgets('tapping outside an expanded menu dismisses both levels', (t) async {
    final picked = <int?>[];
    await t.pumpWidget(host(picked));
    await t.tap(find.byTooltip('Open'));
    await settle(t);
    await t.tap(find.text('Export'));
    await settle(t);
    await t.tapAt(const Offset(750, 560));
    await settle(t);
    expect(find.text('Export'), findsNothing);
    expect(picked, [null]);
  });

  testWidgets('keyboard can open the submenu and select the first enabled child', (t) async {
    final picked = <int?>[];
    await t.pumpWidget(host(picked));
    await t.tap(find.byTooltip('Open'));
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t);
    expect(picked, [2]);
  });
}
