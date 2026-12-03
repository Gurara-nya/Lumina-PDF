import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/controls.dart';
import 'package:lumina_pdf/design/navigation.dart';
import 'package:lumina_pdf/design/overlays.dart';
import 'package:lumina_pdf/widgets/reader/text_actions.dart';
import 'package:material_ui/material_ui.dart';

/// A highlight as drawn: where it is and how strongly it shows (0–1).
typedef _Shot = ({Rect rect, double alpha});

/// The highlight keyed [key] (under [within]); [full] is its alpha, from an
/// [Opacity] or else its colour, when fully shown.
_Shot? _highlight(WidgetTester tester, Key key, double full, {Finder? within}) {
  final finder = within == null ? find.byKey(key) : find.descendant(of: within, matching: find.byKey(key));
  final hits = finder.evaluate().toList();
  if (hits.isEmpty) return null;
  expect(hits, hasLength(1));
  final element = hits.single;
  double? alpha;
  void visit(Element e) {
    if (alpha != null) return;
    final w = e.widget;
    if (w is Opacity) {
      alpha = w.opacity;
    } else if (w is DecoratedBox) {
      final d = w.decoration;
      alpha = (d is ShapeDecoration ? d.color : (d is BoxDecoration ? d.color : null))?.a ?? 0;
    }
    if (alpha == null) e.visitChildElements(visit);
  }

  visit(element);
  final box = element.findRenderObject()! as RenderBox;
  return (rect: box.localToGlobal(Offset.zero) & box.size, alpha: ((alpha ?? 0) / full).clamp(0.0, 1.0));
}

/// Moves a hovering mouse from [from] to [to], one step a frame, and
/// samples the highlight after each frame.
Future<List<_Shot?>> _sweep(
  WidgetTester tester,
  TestGesture mouse,
  Offset from,
  Offset to, {
  required double step,
  required _Shot? Function() sample,
}) async {
  final n = ((to - from).distance / step).ceil().clamp(1, 1000);
  final shots = <_Shot?>[];
  for (var i = 1; i <= n; i++) {
    await mouse.moveTo(Offset.lerp(from, to, i / n)!);
    await tester.pump(const Duration(milliseconds: 16));
    shots.add(sample());
  }
  return shots;
}

/// A highlight that glides: while it shows, it never jumps by most of an
/// item from one frame to the next, and it does not dip out of sight
/// between two items.
void _expectGlide(List<_Shot?> shots, double item) {
  _Shot? last;
  var shown = false, dipped = false;
  for (var i = 0; i < shots.length; i++) {
    final s = shots[i];
    final visible = s != null && s.alpha >= .15;
    if (visible && last != null && last.alpha >= .15) {
      final step = (s.rect.center - last.rect.center).distance;
      expect(step, lessThan(item * .75), reason: 'frame $i: the highlight jumped ${step.toStringAsFixed(1)} px');
    }
    if (shown && !visible) dipped = true;
    if (dipped && visible) fail('frame $i: the highlight vanished between two items and came back');
    if (visible) shown = true;
    last = s;
  }
  expect(shown, isTrue, reason: 'the highlight never showed');
}

Future<void> _settle(WidgetTester tester, [int frames = 30]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<TestGesture> _mouse(WidgetTester tester, Offset at) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: at);
  addTearDown(mouse.removePointer);
  return mouse;
}

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('crossing a gap cancels a submenu dwell while its highlight remains visible', (tester) async {
    final anchor = GlobalKey();
    await tester.pumpWidget(_app(SizedBox(key: anchor)));
    showGlassMenu<int>(
      context: anchor.currentContext!,
      anchor: const Rect.fromLTWH(40, 40, 44, 44),
      entries: const [
        MenuBranch(label: 'Export', entries: [MenuItem(value: 1, label: 'PDF copy')]),
        MenuSection('Other'),
        MenuItem(value: 2, label: 'Close'),
      ],
    );
    await tester.pumpAndSettle();
    final mouse = await _mouse(tester, Offset.zero);
    final branch = tester.getCenter(find.text('Export'));
    await mouse.moveTo(branch);
    await tester.pump(const Duration(milliseconds: 150));
    await mouse.moveTo(tester.getCenter(find.text('Other')));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('PDF copy'), findsNothing);
    expect(find.byKey(const ValueKey('platter')), findsOneWidget);
    await mouse.moveTo(branch);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('PDF copy'), findsNothing);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    expect(find.text('PDF copy'), findsOneWidget);
  });

  for (final dock in [true, false]) {
    testWidgets('each destination has one stable semantic label and selected state (dock=$dock)', (tester) async {
      final selected = ValueNotifier(0);
      addTearDown(selected.dispose);
      await tester.pumpWidget(_app(SizedBox(width: 400, child: ValueListenableBuilder<int>(
        valueListenable: selected,
        builder: (_, value, _) => dock
            ? NavigationDock(
                destinations: const [
                  NavDestination(icon: Icons.home, activeIcon: Icons.home, label: 'One'),
                  NavDestination(icon: Icons.notes, activeIcon: Icons.notes, label: 'Two'),
                  NavDestination(icon: Icons.settings, activeIcon: Icons.settings, label: 'Three'),
                ],
                selectedIndex: value,
                onSelected: (i) => selected.value = i,
              )
            : SegmentedControl<int>(
                segments: const [Segment(0, 'One'), Segment(1, 'Two'), Segment(2, 'Three')],
                selected: value,
                onChanged: (i) => selected.value = i,
              ),
      ))));
      final labels = ['One', 'Two', 'Three'];
      final ids = [for (final label in labels) tester.getSemantics(find.bySemanticsLabel(label)).id];
      selected.value = 2;
      for (var frame = 0; frame < 18; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        for (var i = 0; i < labels.length; i++) {
          final node = tester.getSemantics(find.bySemanticsLabel(labels[i]));
          expect(node.id, ids[i]);
          expect(node, isSemantics(label: labels[i], isSelected: i == 2, hasTapAction: true));
        }
      }
    });
  }

  testWidgets('the menu highlight glides over dividers and section titles', (tester) async {
    late BuildContext host;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            host = context;
            return const SizedBox.expand();
          },
        ),
      ),
    );
    showGlassMenu<String>(
      context: host,
      anchor: const Rect.fromLTWH(40, 40, 44, 44),
      width: 240,
      entries: const [
        MenuItem(value: 'a', label: 'Alpha'),
        MenuItem(value: 'b', label: 'Beta'),
        MenuDivider(),
        MenuSection('Section'),
        MenuItem(value: 'c', label: 'Gamma'),
        MenuItem(value: 'd', label: 'Delta'),
        MenuDivider(),
        MenuItem(value: 'e', label: 'Epsilon'),
      ],
    );
    await tester.pumpAndSettle();
    final body = find.byWidgetPredicate((w) => w.runtimeType.toString().startsWith('_MenuBody'));
    final r = tester.getRect(body);
    final mouse = await _mouse(tester, Offset(r.center.dx, r.top + 12));
    await _settle(tester, 10);
    _Shot? sample() => _highlight(tester, const ValueKey('platter'), .12, within: body);
    final down = await _sweep(tester, mouse, Offset(r.center.dx, r.top + 12), Offset(r.center.dx, r.bottom - 12), step: 9, sample: sample);
    _expectGlide(down, 40);
    final up = await _sweep(tester, mouse, Offset(r.center.dx, r.bottom - 12), Offset(r.center.dx, r.top + 12), step: 9, sample: sample);
    _expectGlide(up, 40);
  });

  testWidgets('the toolbar highlight glides back after a short trip off its edge', (tester) async {
    await tester.pumpWidget(_app(TextSelectionActions(onAction: (_, _) {}, onCopy: () {})));
    await tester.pumpAndSettle();
    final strip = find.byWidgetPredicate((w) => w.runtimeType.toString() == '_ActionStrip');
    final r = tester.getRect(strip);
    final cells = 1 + TextAction.values.length;
    final cell = (r.width - 8) / cells;
    final a = Offset(r.left + 4 + cell * 1.5, r.center.dy);
    final mouse = await _mouse(tester, a);
    await _settle(tester, 20);
    _Shot? sample() => _highlight(tester, const ValueKey('platter'), .12, within: strip);
    final shots = [
      ...await _sweep(tester, mouse, a, Offset(a.dx + cell * .5, r.top - 14), step: 8, sample: sample),
      ...await _sweep(tester, mouse, Offset(a.dx + cell * .5, r.top - 14), Offset(a.dx + cell * 2, r.center.dy), step: 8, sample: sample),
    ];
    await _settle(tester, 4);
    _expectGlide(shots, cell);
  });

  testWidgets('a segmented control’s hover glides between segments and melts into the chosen one', (tester) async {
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 420,
          child: SegmentedControl<int>(
            segments: const [Segment(0, 'One'), Segment(1, 'Two'), Segment(2, 'Three'), Segment(3, 'Four')],
            selected: 0,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    final control = find.byType(SegmentedControl<int>);
    final r = tester.getRect(control);
    final seg = (r.width - 6) / 4;
    final mouse = await _mouse(tester, Offset(r.left + 3 + seg * 1.5, r.center.dy));
    await _settle(tester, 20);
    _Shot? sample() => _highlight(tester, const ValueKey('hover platter'), .05, within: control);
    final across = await _sweep(tester, mouse, Offset(r.left + 3 + seg * 1.5, r.center.dy), Offset(r.left + 3 + seg * 3.5, r.center.dy), step: 7, sample: sample);
    _expectGlide(across, seg);
    // Over the chosen segment the thumb already marks it: the hover fades there.
    final back = await _sweep(tester, mouse, Offset(r.left + 3 + seg * 3.5, r.center.dy), Offset(r.left + 3 + seg * .5, r.center.dy), step: 7, sample: sample);
    await _settle(tester, 30);
    final rest = sample();
    expect(rest == null || rest.alpha < .05, isTrue);
    expect(back.whereType<_Shot>(), isNotEmpty);
  });

  testWidgets('the tab dock’s hover glides along the bar', (tester) async {
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 400,
          child: NavigationDock(
            destinations: const [
              NavDestination(icon: Icons.home_outlined, activeIcon: Icons.home, label: 'Home'),
              NavDestination(icon: Icons.notes_outlined, activeIcon: Icons.notes, label: 'Notes'),
              NavDestination(icon: Icons.settings_outlined, activeIcon: Icons.settings, label: 'Settings'),
            ],
            selectedIndex: 0,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    final selector = find.byType(LiquidSelector);
    final r = tester.getRect(selector);
    final item = (r.width - 8) / 3;
    final mouse = await _mouse(tester, Offset(r.left + 4 + item * 1.5, r.center.dy));
    await _settle(tester, 20);
    final shots = await _sweep(
      tester,
      mouse,
      Offset(r.left + 4 + item * 1.5, r.center.dy),
      Offset(r.left + 4 + item * 2.7, r.center.dy),
      step: 6,
      sample: () => _highlight(tester, const ValueKey('hover platter'), .4, within: selector),
    );
    _expectGlide(shots, item);
  });

  testWidgets('a button group’s hover glides from button to button', (tester) async {
    await tester.pumpWidget(
      _app(
        GlassButtonGroup(
          size: 44,
          items: [
            GlassGroupItem(icon: Icons.search, onPressed: () {}),
            GlassGroupItem(icon: Icons.bookmark_border, onPressed: () {}),
            GlassGroupItem(icon: Icons.more_horiz, onPressed: () {}),
          ],
        ),
      ),
    );
    final group = find.byType(GlassButtonGroup);
    final r = tester.getRect(group);
    final mouse = await _mouse(tester, Offset(r.left + 22, r.center.dy));
    await _settle(tester, 20);
    final shots = await _sweep(
      tester,
      mouse,
      Offset(r.left + 22, r.center.dy),
      Offset(r.right - 10, r.center.dy),
      step: 5,
      sample: () => _highlight(tester, const ValueKey('hover platter'), .08, within: group),
    );
    _expectGlide(shots, 44);
  });

  testWidgets('a label passing under a gliding thumb crossfades its weight instead of switching', (tester) async {
    var selected = 0;
    late StateSetter set;
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) {
            set = setState;
            return SizedBox(
              width: 420,
              child: SegmentedControl<int>(
                segments: const [Segment(0, 'One'), Segment(1, 'Two'), Segment(2, 'Three')],
                selected: selected,
                onChanged: (v) => setState(() => selected = v),
              ),
            );
          },
        ),
      ),
    );
    expect(find.text('Two'), findsOneWidget);
    set(() => selected = 2);
    var layered = false;
    for (var i = 0; i < 40 && !layered; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      layered = find.text('Two').evaluate().length == 2;
    }
    expect(layered, isTrue, reason: 'mid-glide, the passed label shows both weights at once');
    await tester.pumpAndSettle();
    expect(find.text('Two'), findsOneWidget);
    expect(find.text('Three'), findsOneWidget);
  });
}
