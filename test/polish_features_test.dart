import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/colors.dart';
import 'package:lumina_pdf/design/controls.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/navigation.dart';
import 'package:lumina_pdf/design/surface.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/models/preferences.dart';
import 'package:lumina_pdf/screens/large_title.dart';
import 'package:lumina_pdf/screens/library_screen.dart';
import 'package:lumina_pdf/screens/settings_screen.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:lumina_pdf/widgets/reader/liquid_text_selection.dart';
import 'package:lumina_pdf/widgets/reader/text_actions.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget child, {TargetPlatform platform = TargetPlatform.windows}) {
  final theme = buildLuminaTheme(brightness: Brightness.light, seed: AccentPreset.values.first.color).copyWith(platform: platform);
  return MaterialApp(
    theme: theme,
    home: GlassTheme(
      data: GlassThemeData.fromScheme(theme.colorScheme, opaqueColor: theme.colorScheme.surfaceContainerHigh),
      child: Scaffold(body: child),
    ),
  );
}

class _StubStorage extends StorageService {
  AppPreferences savedPrefs = const AppPreferences();

  @override
  Future<AppPreferences> loadPreferences() async => savedPrefs;

  @override
  Future<void> savePreferences(AppPreferences v) async {
    savedPrefs = v;
  }

  @override
  Future<List<RecentDocument>> loadRecentDocuments() async => [
    RecentDocument(
      path: 'sample.pdf',
      title: '测试样本文档.pdf',
      lastOpenedAt: DateTime.now(),
      lastPage: 2,
      pageCount: 10,
      annotationCount: 3,
      isSample: true,
    ),
  ];

  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}

  @override
  Future<Map<String, int>> loadActivity() async => {};

  @override
  Future<void> saveActivity(Map<String, int> activity) async {}
}

class _StubApp extends AppController {
  _StubApp(_StubStorage storage) : super(storage: storage);

  final List<RecentDocument> _docs = [
    RecentDocument(
      path: 'sample.pdf',
      title: '测试样本文档.pdf',
      lastOpenedAt: DateTime.now(),
      lastPage: 2,
      pageCount: 10,
      annotationCount: 3,
      isSample: true,
    ),
  ];

  @override
  List<RecentDocument> get recentDocuments => List.unmodifiable(_docs);

  @override
  List<RecentDocument> libraryView({String query = '', LibraryFilter filter = LibraryFilter.all}) => _docs;
}

Future<void> _frames(WidgetTester tester, int count) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  for (final (grid, dragOutside, platform) in [
    (true, false, TargetPlatform.android),
    (false, false, TargetPlatform.android),
    (true, true, TargetPlatform.windows),
  ]) {
    testWidgets('a long-pressed shelf PDF returns to the contact point ($platform, grid $grid, drag outside $dragOutside)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = platform == TargetPlatform.android ? const Size(390, 844) : const Size(1080, 880);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final app = _StubApp(_StubStorage());
      await app.updatePrefs((p) => p.copyWith(libraryGrid: grid));
      await tester.pumpWidget(_wrap(LibraryScreen(app: app), platform: platform));
      final doc = find.byKey(const ValueKey('sample.pdf'));
      await tester.ensureVisible(doc);
      await _frames(tester, 40);
      final home = tester.getRect(doc);
      final touch = home.topLeft + Offset(home.width * .70, home.height * .55);
      final finger = await tester.startGesture(touch);
      await tester.pump(const Duration(milliseconds: 550));
      await _frames(tester, 32);
      final surface = find.byKey(const ValueKey('menu morph surface'));
      expect(surface, findsOneWidget);
      const outside = Offset(5, 100);
      if (dragOutside) {
          final pin = find.descendant(of: find.byKey(const ValueKey('menu rows')), matching: find.text('置顶'));
          await finger.moveTo(tester.getCenter(pin));
        await _frames(tester, 5);
        await finger.moveTo(outside);
        await _frames(tester, 5);
        await finger.up();
      } else {
        await finger.up();
        await _frames(tester, 32);
        await tester.tapAt(outside);
      }
      await tester.pump();
      var width = double.infinity, distance = double.infinity, alpha = 1.0;
      for (var i = 0; i < 100 && surface.evaluate().isNotEmpty; i++) {
        final box = tester.renderObject<RenderBox>(surface);
        final shape = tester.widget<GooGlass>(surface).shape;
        final r = MatrixUtils.transformRect(box.getTransformTo(null), shape.path.getBounds());
        final opacity = tester
            .widgetList<Opacity>(find.ancestor(of: surface, matching: find.byType(Opacity)))
            .fold(1.0, (a, w) => a * w.opacity);
        expect(r.width, lessThanOrEqualTo(width + .1));
        expect((r.center - touch).distance, lessThanOrEqualTo(distance + .1));
        expect(opacity, lessThanOrEqualTo(alpha + .001));
        if (r.width < 24) expect(opacity, lessThan(.05), reason: 'no bead left on the shelf');
        width = r.width;
        distance = (r.center - touch).distance;
        alpha = opacity;
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(surface, findsNothing);
      expect(distance, lessThan(.5));
      expect(width, lessThan(1));
      expect(alpha, 0);
      expect(tester.getRect(doc), home);
      expect(app.openTabs, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      app.dispose();
    });
  }

  testWidgets('buttons keep dragging smoothly far away without cancelling mid-hold', (tester) async {
    double? lastScale;
    Offset? lastPull;
    await tester.pumpWidget(
      _wrap(
        Center(
          child: ElasticPress(
            onTap: () {},
            builder: (context, press) {
              lastScale = 1 + 0.12 * press;
              lastPull = PressScope.maybeOf(context)?.pull;
              return const LiquidGlass(
                borderRadius: 22,
                child: SizedBox(width: 44, height: 44, child: Icon(Icons.add)),
              );
            },
          ),
        ),
      ),
    );
    final center = tester.getCenter(find.byIcon(Icons.add));
    final g = await tester.startGesture(center, kind: PointerDeviceKind.touch);
    // Drag 180px away — far beyond tap slop — while still holding.
    await g.moveBy(const Offset(90, 0));
    await _frames(tester, 6);
    await g.moveBy(const Offset(90, 40));
    await _frames(tester, 14);

    // Must still be actively pressed & stretched, NOT cancelled back to 0.
    expect(lastScale, greaterThan(1.08));
    expect(lastPull!.dx, greaterThan(16));
    expect(lastPull!.dy, greaterThan(4));

    // Releasing settles smoothly back to rest.
    await g.up();
    await _frames(tester, 60);
    expect(lastScale, closeTo(1.0, 0.005));
    expect(lastPull!.distance, lessThan(0.5));
  });

  testWidgets('LiquidSelector survives off-axis vertical drag without cancelling', (tester) async {
    var selected = 0;
    await tester.pumpWidget(
      _wrap(
        Center(
          child: SizedBox(
            width: 260,
            child: StatefulBuilder(
              builder: (context, setState) => LiquidSelector(
                count: 3,
                selectedIndex: selected,
                onSelected: (i) => setState(() => selected = i),
                height: 56,
                itemBuilder: (context, i, _, _) => Center(child: Text('Tab $i')),
              ),
            ),
          ),
        ),
      ),
    );
    final g = await tester.startGesture(tester.getCenter(find.text('Tab 0')));
    await g.moveBy(const Offset(0, -120));
    await _frames(tester, 4);
    await g.moveBy(const Offset(180, -30));
    await _frames(tester, 16);
    await g.up();
    await _frames(tester, 60);
    expect(selected, 2);
  });

  testWidgets('scrolled LargeTitleScrollView wraps only the short title in a left capsule', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1100, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _wrap(
        LargeTitleScrollView(
          title: '书架',
          actions: [GlassActionButton(icon: Icons.add, label: '打开 PDF', onPressed: () {})],
          slivers: [
            SliverList.builder(
              itemCount: 30,
              itemBuilder: (_, i) => SizedBox(height: 60, child: Text('Row $i')),
            ),
          ],
        ),
      ),
    );
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -240));
    await tester.pumpAndSettle();

    final capsule = find.byKey(const ValueKey('collapsed-title-capsule'));
    expect(capsule, findsOneWidget);
    final rect = tester.getRect(capsule);
    // Compact capsule around the two characters — much narrower than a full-width bar.
    expect(rect.width, lessThan(140));
    expect(rect.height, closeTo(40, 0.5));
  });

  testWidgets('SettingsScreen removes top Liquid Glass preview card and persists mouse scroll speed', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final storage = _StubStorage();
    final app = _StubApp(storage);
    addTearDown(app.dispose);

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap(SettingsScreen(app: app)));
    await tester.pumpAndSettle();

    expect(find.textContaining('Liquid Glass · Material You'), findsNothing);
    expect(find.text('鼠标滚轮速度'), findsOneWidget);
    expect(find.text('1.0×'), findsOneWidget);

    await app.updatePrefs((p) => p.copyWith(mouseScrollSpeed: 2.4));
    await tester.pumpAndSettle();
    expect(find.text('2.4×'), findsOneWidget);
    expect(storage.savedPrefs.mouseScrollSpeed, closeTo(2.4, 0.001));
  });

  testWidgets('Library search field matches Open PDF button height and cards have liquid glass touch response', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final storage = _StubStorage();
    final app = _StubApp(storage);
    addTearDown(app.dispose);

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap(LibraryScreen(app: app)));
    await _frames(tester, 30);

    final searchRect = tester.getRect(find.byKey(const ValueKey('library-search-field')));
    final openRect = tester.getRect(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byKey(const ValueKey('library-open-pdf-button')),
      ),
    );
    expect(searchRect.height, closeTo(openRect.height, 0.01));
    expect(searchRect.center.dy, closeTo(openRect.center.dy, 0.5));

    // Home cards are wrapped in liquid Panel (LiquidGlass + ElasticPress).
    final panels = tester.widgetList<Panel>(find.byType(Panel)).toList();
    expect(panels, isNotEmpty);
    expect(panels.every((p) => p.liquid), isTrue);

    // Pressing a dashboard card swells it cleanly with no errors.
    final statFinder = find.text('本周阅读');
    expect(statFinder, findsOneWidget);
    final g = await tester.startGesture(tester.getCenter(statFinder));
    await _frames(tester, 10);
    await g.up();
    await _frames(tester, 30);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('AnimatedFloatingToolbar animates both appearance and disappearance smoothly', (tester) async {
    final visible = ValueNotifier<bool>(false);
    addTearDown(visible.dispose);
    const anchor = Rect.fromLTWH(200, 300, 120, 20);
    const area = Rect.fromLTWH(12, 60, 600, 600);

    await tester.pumpWidget(
      _wrap(
        Stack(
          children: [
            Positioned.fill(
              child: ValueListenableBuilder<bool>(
                valueListenable: visible,
                builder: (context, show, _) => AnimatedFloatingToolbar(
                  visible: show,
                  contentKey: show ? 'sel' : null,
                  anchor: show ? anchor : null,
                  area: area,
                  child: show ? TextSelectionActions(onAction: (_, _) {}, onCopy: () {}) : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    expect(find.byType(TextSelectionActions), findsNothing);

    // Pop in
    visible.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(TextSelectionActions), findsOneWidget);
    final opacityIn = tester.widget<Opacity>(
      find.ancestor(of: find.byType(TextSelectionActions), matching: find.byType(Opacity)).first,
    );
    expect(opacityIn.opacity, inExclusiveRange(0.0, 1.0));
    await tester.pumpAndSettle();

    // Dismiss — must remain painted mid-exit animation with partial opacity & ignored pointers!
    visible.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(find.byType(TextSelectionActions), findsOneWidget);
    final opacityOut = tester.widget<Opacity>(
      find.ancestor(of: find.byType(TextSelectionActions), matching: find.byType(Opacity)).first,
    );
    expect(opacityOut.opacity, inExclusiveRange(0.05, 0.98));
    final ignoreOut = tester.widget<IgnorePointer>(
      find.ancestor(of: find.byType(TextSelectionActions), matching: find.byType(IgnorePointer)).first,
    );
    expect(ignoreOut.ignoring, isTrue);

    // After settling, toolbar is fully unmounted.
    await tester.pumpAndSettle();
    expect(find.byType(TextSelectionActions), findsNothing);
  });

  group('buildContinuousSelectionContours', () {
    test('fuses consecutive lines into one continuous contour including inter-line gap', () {
      final contours = buildContinuousSelectionContours(const [
        Rect.fromLTRB(120, 100, 420, 118), // indented first line
        Rect.fromLTRB(60, 124, 421, 142), // full second line (nearly aligned right edge)
        Rect.fromLTRB(61, 148, 260, 166), // shorter last line (nearly aligned left edge)
      ]);
      expect(contours.length, 1);
      final c = contours.single;
      // Covers interior of every line
      expect(c.path.contains(const Offset(200, 109)), isTrue);
      expect(c.path.contains(const Offset(100, 133)), isTrue);
      expect(c.path.contains(const Offset(120, 157)), isTrue);
      // Bridges inter-line leading gaps cleanly into one unified glass body
      expect(c.path.contains(const Offset(200, 121)), isTrue);
      expect(c.path.contains(const Offset(150, 145)), isTrue);
      // Respects indented top-left and short bottom-right cutouts (not a crude bounding box)
      expect(c.path.contains(const Offset(75, 106)), isFalse);
      expect(c.path.contains(const Offset(360, 160)), isFalse);
    });

    test('keeps non-overlapping lines as separate clean capsules', () {
      final contours = buildContinuousSelectionContours(const [
        Rect.fromLTRB(300, 100, 420, 118),
        Rect.fromLTRB(60, 124, 180, 142),
      ]);
      expect(contours.length, 2);
      expect(contours[0].path.contains(const Offset(360, 109)), isTrue);
      expect(contours[1].path.contains(const Offset(120, 133)), isTrue);
    });
  });

  testWidgets('LiquidGlassPath paints an arbitrary multi-line contour without errors', (tester) async {
    final contours = buildContinuousSelectionContours(const [
      Rect.fromLTRB(80, 40, 280, 60),
      Rect.fromLTRB(40, 66, 280, 86),
      Rect.fromLTRB(40, 92, 180, 112),
    ]);
    final c = contours.single;
    await tester.pumpWidget(
      _wrap(
        Center(
          child: SizedBox(
            width: 320,
            height: 160,
            child: LiquidGlassPath(
              path: c.path,
              bounds: c.bounds,
              rimRadius: c.cornerRadius,
              tint: Colors.blue,
              tintOpacity: 0.18,
              outlineColor: Colors.blue.withValues(alpha: 0.4),
              outlineWidth: 1,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppSwitch and SegmentedControl survive long drags without cancelling', (tester) async {
    var toggled = false;
    var seg = 0;
    await tester.pumpWidget(
      _wrap(
        Center(
          child: StatefulBuilder(
            builder: (context, setState) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppSwitch(value: toggled, onChanged: (v) => setState(() => toggled = v)),
                const SizedBox(height: 24),
                SizedBox(
                  width: 240,
                  child: SegmentedControl<int>(
                    selected: seg,
                    onChanged: (v) => setState(() => seg = v),
                    segments: const [
                      Segment(0, '一'),
                      Segment(1, '二'),
                      Segment(2, '三'),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // Drag AppSwitch far to the right and slightly down — still toggles on release.
    final g1 = await tester.startGesture(tester.getCenter(find.byType(AppSwitch)));
    await g1.moveBy(const Offset(140, 28));
    await _frames(tester, 12);
    await g1.up();
    await _frames(tester, 40);
    expect(toggled, isTrue);

    // Drag SegmentedControl far past the third segment — selects last segment cleanly.
    final g2 = await tester.startGesture(tester.getCenter(find.text('一')));
    await g2.moveBy(const Offset(260, -24));
    await _frames(tester, 12);
    await g2.up();
    await _frames(tester, 40);
    expect(seg, 2);
  });
}
