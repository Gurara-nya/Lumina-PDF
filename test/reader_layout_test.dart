import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType, ImageByteFormat, PointerDeviceKind;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:lumina_pdf/design/overlays.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lumina_pdf/design/controls.dart';
import 'package:lumina_pdf/design/fold_layout.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/models/preferences.dart';
import 'package:lumina_pdf/screens/reader_screen.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:lumina_pdf/state/reader_controller.dart';
import 'package:lumina_pdf/widgets/reader/page_navigation.dart';
import 'package:lumina_pdf/widgets/reader/page_layer.dart';
import 'package:lumina_pdf/services/document_file_service.dart';
import 'package:lumina_pdf/widgets/reader/reader_chrome.dart';
import 'package:lumina_pdf/widgets/reader/reader_panels.dart';
import 'package:lumina_pdf/widgets/reader/tool_dock.dart';

class _MemoryStorage extends StorageService {
  @override
  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) async {}
  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}
}

class _App extends AppController {
  _App() : super(storage: _MemoryStorage());
  @override
  List<OpenDocumentTab> get openTabs =>
      List.generate(3, (i) => OpenDocumentTab(id: 'slot$i', path: 'example-$i.pdf', title: '$i'));
  @override
  AppPreferences get prefs => const AppPreferences(autoSaveToPdf: false);
}

Future<void> _advance(WidgetTester tester, int n) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  testWidgets('the reader More button takes over before the returning menu disappears', (tester) async {
    final app = _App();
    const paint = ValueKey('reader paint');
    await tester.pumpWidget(RepaintBoundary(key: paint, child: _host(app, _tab(), TargetPlatform.windows, 1)));
    final more = find.byTooltip('更多');
    final source = find.descendant(of: more, matching: find.byType(MenuSource));
    final surface = find.byKey(const ValueKey('menu morph surface'));
    final target = tester.getRect(more);
    Future<int> darkestInk() async {
      final root = tester.renderObject<RenderRepaintBoundary>(find.byKey(paint));
      final crop = Rect.fromCenter(center: root.globalToLocal(target.center), width: 16, height: 6);
      return (await tester.runAsync(() async {
        final image = await root.toImage();
        try {
          final rgba = (await image.toByteData(format: ImageByteFormat.rawRgba))!;
          var darkest = 255;
          for (var y = crop.top.ceil(); y < crop.bottom; y++) {
            for (var x = crop.left.ceil(); x < crop.right; x++) {
              final red = rgba.getUint8((y * image.width + x) * 4);
              if (red < darkest) darkest = red;
            }
          }
          return darkest;
        } finally {
          image.dispose();
        }
      }))!;
    }

    Rect outline() {
      final shape = tester.widget<GooGlass>(surface).shape;
      final box = tester.renderObject<RenderBox>(surface);
      return MatrixUtils.transformRect(box.getTransformTo(null), shape.path.getBounds());
    }

    double paintedOpacity(Finder target) => tester
        .widgetList<Opacity>(find.ancestor(of: target, matching: find.byType(Opacity)))
        .fold(1.0, (alpha, widget) => alpha * widget.opacity);
    double buttonOpacity() =>
        tester.widget<Opacity>(find.descendant(of: source, matching: find.byType(Opacity)).first).opacity;

    final inkAtRest = await darkestInk();
    expect(inkAtRest, lessThan(96));
    await tester.tap(more, kind: PointerDeviceKind.mouse);
    await _advance(tester, 40);
    expect(buttonOpacity(), 0);
    await tester.tap(find.text('文档导航'), kind: PointerDeviceKind.mouse);
    await _advance(tester, 30);
    await tester.tapAt(const Offset(8, 560), kind: PointerDeviceKind.mouse);
    await tester.pump();
    final frames = <double>[];
    var previous = outline();
    while (surface.evaluate().isNotEmpty && frames.length < 60) {
      final visible = buttonOpacity();
      frames.add(visible);
      expect(visible + paintedOpacity(surface), closeTo(1, .001));
      final current = outline();
      for (final (edge, last, home) in [
        (current.left, previous.left, target.left),
        (current.right, previous.right, target.right),
        (current.top, previous.top, target.top),
        (current.bottom, previous.bottom, target.bottom),
      ]) {
        expect(
          edge,
          inInclusiveRange(last < home ? last - .15 : home - .15, last > home ? last + .15 : home + .15),
          reason: 'every edge travels directly back to the More button',
        );
      }
      if (visible > .01) {
        expect((current.topLeft - target.topLeft).distance, lessThan(.3));
        expect((current.bottomRight - target.bottomRight).distance, lessThan(.3));
        expect(await darkestInk(), closeTo(inkAtRest, 8), reason: 'the dots retain their contrast during handoff');
      }
      previous = current;
      await tester.pump(const Duration(milliseconds: 12));
    }
    expect(surface, findsNothing);
    expect(frames.where((v) => v > 0 && v < 1).length, greaterThan(3));
    expect(frames.last, closeTo(1, .01));
    expect(buttonOpacity(), 1);
    await tester.tap(more, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 24));
    final glyph = find.descendant(of: find.byKey(const ValueKey('menu glyph')), matching: find.byType(RawImage));
    expect(glyph, findsOneWidget);
    final beforeGlyph = paintedOpacity(glyph), beforeButton = buttonOpacity();
    expect(beforeButton, inExclusiveRange(0, 1));
    await tester.tapAt(const Offset(8, 560), kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(paintedOpacity(glyph), closeTo(beforeGlyph, .001));
    expect(buttonOpacity(), closeTo(beforeButton, .001));
    await _advance(tester, 14);
    expect(surface, findsNothing);
    expect(buttonOpacity(), 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    app.dispose();
  });

  testWidgets('narrow search reverses inside the title capsule and releases keyboard focus', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(210, 740);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final app = _App();
    await tester.pumpWidget(_host(app, _tab(), TargetPlatform.android, 1));
    final more = find.descendant(of: find.byTooltip('更多'), matching: find.byType(MenuSource));
    final source = tester.state(more);
    final capsule = find.byType(GlassSearchMorph);
    final closed = tester.getRect(capsule);
    final bar = tester.widget<ReaderTopBar>(find.byType(ReaderTopBar));

    await tester.tap(find.byTooltip('更多'));
    await _advance(tester, 40);
    await tester.tap(find.text('搜索全文'));
    await tester.pump();
    expect(tester.getRect(capsule), closed);
    await _advance(tester, 5);
    final midway = tester.getRect(capsule);
    expect(midway.width, inExclusiveRange(closed.width, tester.getSize(find.byType(ReaderTopBar)).width));
    final input = tester.widget<TextField>(find.byType(TextField)).focusNode!;

    bar.controller.setSearchActive(false);
    await tester.pump();
    expect(tester.getRect(capsule), midway);
    await _advance(tester, 7);
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode, same(input));
    expect(input.canRequestFocus, isFalse);
    expect(input.hasFocus, isFalse);
    bar.controller.setSearchActive(true);
    await tester.pump();
    await _advance(tester, 40);
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isTrue);
    await tester.tap(find.byTooltip('关闭 (Esc)'));
    await _advance(tester, 45);
    expect(tester.getRect(capsule), closed);
    expect(tester.state(more), same(source));
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    app.dispose();
  });

  for (final search in [false, true]) {
    testWidgets('a connected group moves both targets and its glass, search=$search', (tester) async {
      final taps = <int>[];
      final actions = [
        GlassGroupItem(icon: Icons.search, tooltip: 'search', onPressed: () => taps.add(0)),
        GlassGroupItem(icon: Icons.bookmark_border, tooltip: 'bookmark', badge: 2, onPressed: () => taps.add(1)),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: search ? 430 : 88,
                child: search
                    ? GlassSearchMorph(
                        open: false,
                        size: 44,
                        items: actions,
                        field: const Text('query'),
                        leading: const Text('document'),
                      )
                    : GlassButtonGroup(size: 44, items: actions),
              ),
            ),
          ),
        ),
      );
      final left = find.byIcon(Icons.search), right = find.byIcon(Icons.bookmark_border);
      Rect rect(Finder f) {
        final box = tester.renderObject<RenderBox>(f);
        return Rect.fromPoints(box.localToGlobal(Offset.zero), box.localToGlobal(box.size.bottomRight(Offset.zero)));
      }

      Rect glassBounds() {
        final f = find.byType(GooGlass);
        final box = tester.renderObject<RenderBox>(f);
        final shape = tester.widget<GooGlass>(f).shape.bounds;
        return Rect.fromPoints(box.localToGlobal(shape.topLeft), box.localToGlobal(shape.bottomRight));
      }

      final shell = glassBounds();
      final a = rect(left), b = rect(right), badge = rect(find.byType(CountBadge));
      final title = search ? rect(find.text('document')) : null;
      final finger = await tester.startGesture(b.center);
      await _advance(tester, 12);
      await finger.moveBy(const Offset(12, 6));
      await _advance(tester, 12);
      final x = rect(left), y = rect(right);
      final scale = x.width / a.width;
      expect(scale, greaterThan(1.04));
      expect(y.width / b.width, closeTo(scale, .002));
      expect(glassBounds().width / shell.width, closeTo(scale, .002));
      expect(
        glassBounds().center.dx - shell.center.dx,
        closeTo((x.center.dx + y.center.dx - a.center.dx - b.center.dx) / 2, .04),
      );
      expect((y.center.dx - x.center.dx) / (b.center.dx - a.center.dx), closeTo(scale, .002));
      expect(rect(find.byType(CountBadge)).width / badge.width, closeTo(scale, .002));
      expect((x.center + y.center).dx / 2, greaterThan((a.center + b.center).dx / 2 + 1));
      if (search) expect(rect(find.text('document')), title);
      await finger.up();
      await _advance(tester, 85);
      expect(taps, [1]);
      expect(rect(left).width, closeTo(a.width, .02));
      await tester.tap(find.byTooltip('search'));
      await _advance(tester, 85);
      expect(taps, [1, 0]);
      Focus.of(tester.element(right)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _advance(tester, 50);
      expect(taps, [1, 0, 1]);
    });
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('long dirty status, multiple tabs, text scaling and narrow search on $platform', (tester) async {
      final app = _App();
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1;
      final tab = _tab();
      for (final width in [210.0, 260.0, 280.0, 320.0, 360.0, 390.0, 480.0, 720.0, 768.0]) {
        tester.view.physicalSize = Size(width, 800);
        for (final scale in [1.0, 1.6, 2.0]) {
          await tester.pumpWidget(_host(app, tab, platform, scale));
          await tester.pump();
          final bar = tester.widget<ReaderTopBar>(find.byType(ReaderTopBar));
          bar.controller.updateViewportMetrics(page: 1024, totalPages: 12500);
          await tester.pump();
          expect(bar.controller.syncState, PdfSyncState.pending);
          expect(find.textContaining('有改动未写入'), findsNothing);
          final dot = tester.widget<DecoratedBox>(find.byKey(const ValueKey('document sync color')));
          expect((dot.decoration as BoxDecoration).color, isNotNull);
          expect(
            find.byWidgetPredicate((w) => w is Semantics && (w.properties.label?.contains('有改动未写入') ?? false)),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull, reason: 'width=$width, text=$scale');
        }
      }
      tester.view.physicalSize = const Size(320, 740);
      await tester.pump();
      await tester.tap(find.byTooltip('搜索 (Ctrl+F)'));
      await _advance(tester, 45);
      expect(find.byType(TextField), findsOneWidget);
      final controls = tester.widget<ReaderSearchControls>(find.byType(ReaderSearchControls));
      controls.onShowResults();
      await _advance(tester, 35);
      expect(find.byType(ReaderPanelContent), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      app.dispose();
    });
  }

  testWidgets('a live reader survives book, tabletop and flat posture', (tester) async {
    final app = _App(), tab = _tab();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(840, 760);
    const vertical = DisplayFeature(
      bounds: Rect.fromLTWH(410, 0, 20, 760),
      type: DisplayFeatureType.hinge,
      state: DisplayFeatureState.postureFlat,
    );
    const horizontal = DisplayFeature(
      bounds: Rect.fromLTWH(0, 370, 840, 0),
      type: DisplayFeatureType.fold,
      state: DisplayFeatureState.postureHalfOpened,
    );
    const flat = DisplayFeature(
      bounds: Rect.fromLTWH(420, 0, 0, 760),
      type: DisplayFeatureType.fold,
      state: DisplayFeatureState.postureFlat,
    );
    ReaderController? saved;
    for (final hinge in [vertical, horizontal, flat, vertical]) {
      await tester.pumpWidget(_host(app, tab, TargetPlatform.android, 1, [hinge]));
      await tester.pump();
      final bar = tester.widget<ReaderTopBar>(find.byType(ReaderTopBar));
      if (saved == null) {
        saved = bar.controller;
        saved.updateViewportMetrics(page: 7, totalPages: 15);
        saved.selectTool(AnnotationTool.pen);
        await _advance(tester, 30);
      }
      expect(bar.controller, same(saved));
      expect(saved.currentPage, 7);
      expect(saved.activeTool, AnnotationTool.pen);
      if (hinge == flat) {
        expect(find.byType(ReaderPanelContent), findsNothing);
      } else {
        expect(find.byType(ReaderPanelContent), findsOneWidget);
        final top = tester.getRect(find.byType(ReaderTopBar));
        final panel = tester.getRect(find.byType(ReaderPanelContent));
        expect(find.byType(ToolDock), findsNothing, reason: 'The resting reader gives the page the full pane.');
        if (hinge == vertical) {
          expect(top.right, lessThanOrEqualTo(410));
          expect(panel.left, greaterThanOrEqualTo(430));
        } else {
          expect(top.bottom, lessThanOrEqualTo(370));
          expect(panel.top, greaterThanOrEqualTo(370));
        }
      }
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    app.dispose();
  });

  testWidgets('an open phone panel moves to the companion when unfolded', (tester) async {
    final app = _App(), tab = _tab();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_host(app, tab, TargetPlatform.android, 1));
    await tester.pump();
    final bar = tester.widget<ReaderTopBar>(find.byType(ReaderTopBar));
    bar.onTogglePanel();
    await _advance(tester, 40);
    expect(find.byType(DraggableScrollableSheet), findsOneWidget);
    bar.controller.openPanel(ReaderPanel.bookmarks);
    tester.view.physicalSize = const Size(840, 760);
    await tester.pumpWidget(
      _host(app, tab, TargetPlatform.android, 1, const [
        DisplayFeature(
          bounds: Rect.fromLTWH(410, 0, 20, 760),
          type: DisplayFeatureType.hinge,
          state: DisplayFeatureState.postureFlat,
        ),
      ]),
    );
    await _advance(tester, 35);
    expect(find.byType(DraggableScrollableSheet), findsNothing);
    expect(find.byType(ReaderPanelContent), findsOneWidget);
    expect(tester.getRect(find.byType(ReaderPanelContent)).left, greaterThanOrEqualTo(430));
    expect(bar.controller.panel, ReaderPanel.bookmarks);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    app.dispose();
  });

  testWidgets('a menu and a dialog launched from the second pane stay on that display', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 650);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext from;
    await tester.pumpWidget(
      MaterialApp(
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(
            displayFeatures: const [
              DisplayFeature(
                bounds: Rect.fromLTWH(390, 0, 20, 650),
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: child!,
        ),
        home: Scaffold(
          body: FoldWorkspace(
            primary: (_, _) => const SizedBox.expand(),
            companion: (c, _) => Center(
              child: Builder(
                builder: (c) {
                  from = c;
                  return const SizedBox(width: 46, height: 46);
                },
              ),
            ),
          ),
        ),
      ),
    );
    showGlassMenu<String>(
      context: from,
      anchor: globalRectOf(from),
      entries: const [MenuItem(value: 'ok', label: '旁屏菜单')],
    );
    await _advance(tester, 45);
    expect(tester.getRect(find.text('旁屏菜单')).left, greaterThanOrEqualTo(410));
    Navigator.of(from).pop();
    await _advance(tester, 35);
    showGlassDialog<void>(context: from, builder: (_) => const Text('旁屏对话框'));
    await _advance(tester, 38);
    expect(tester.getRect(find.text('旁屏对话框')).left, greaterThanOrEqualTo(410));
    Navigator.of(from).pop();
    await _advance(tester, 30);
    expect(tester.takeException(), isNull);
  });

  test('a multi-page text comment is saved and undone as a single edit', () {
    final reader = ReaderController(
      filePath: 'fixture.pdf',
      title: 'fixture',
      storage: _MemoryStorage(),
      files: DocumentFileService(),
      canWrite: true,
      author: 'test',
    );
    addTearDown(reader.dispose);
    final marks = [
      for (final page in [1, 2])
        TextMarkupAnnotation(
          id: 'page-$page',
          pageNumber: page,
          colorValue: 0xffffd43b,
          opacity: .5,
          createdAt: DateTime(2026),
          author: 'test',
          markupKind: TextMarkupKind.highlight,
          rects: const [NormRect(.1, .2, .4, .23)],
          quotedText: 'Page $page',
          comment: 'Shared note',
        ),
    ];
    reader.addAnnotations(marks, selectFirst: true);
    expect(reader.annotationCount, 2);
    expect(reader.selectedAnnotationId, marks.first.id);
    reader.undo();
    expect(reader.annotations, isEmpty);
    expect(reader.canUndo, isFalse);
    reader.redo();
    expect(reader.annotations.map((a) => a.pageNumber), [1, 2]);
    expect(reader.annotations.map((a) => a.comment), everyElement('Shared note'));
  });

  testWidgets('page text waits for a markup tool and is shared across markup switches', (tester) async {
    final reader = ReaderController(
      filePath: 'fixture.pdf',
      title: 'fixture',
      storage: _MemoryStorage(),
      files: DocumentFileService(),
      canWrite: true,
      author: 'test',
    );
    var requests = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageAnnotationLayer(
            pageNumber: 1,
            pageSize: const Size(400, 500),
            controller: reader,
            loadText: (_) async {
              requests++;
              return null;
            },
            darkPage: false,
            onCreateNote: (_, _) {},
            onCreateTextBox: (_, _) {},
            onOpenAnnotation: (_) {},
          ),
        ),
      ),
    );
    expect(requests, 0);
    reader.selectTool(AnnotationTool.pen);
    await tester.pump();
    expect(requests, 0);
    reader.selectTool(AnnotationTool.highlight);
    await tester.pump();
    expect(requests, 1);
    reader.selectTool(AnnotationTool.underline);
    await tester.pump();
    expect(requests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    reader.dispose();
  });

  test('flat creases, cutouts and very unequal sub-screens', () {
    const hinge = DisplayFeature(
      bounds: Rect.fromLTWH(110, 0, 10, 650),
      type: DisplayFeatureType.hinge,
      state: DisplayFeatureState.unknown,
    );
    final layout = FoldPanes.from(const MediaQueryData(size: Size(600, 650), displayFeatures: [hinge]));
    expect(layout.primary.left, 120);
    expect(layout.companion, isNull);
    final cut = FoldPanes.from(
      const MediaQueryData(
        size: Size(600, 650),
        displayFeatures: [
          DisplayFeature(
            bounds: Rect.fromLTWH(250, 0, 50, 20),
            type: DisplayFeatureType.cutout,
            state: DisplayFeatureState.unknown,
          ),
        ],
      ),
    );
    expect(cut.primary.width, 600);
    expect(cut.companion, isNull);
  });

  test('manual page history branches after a new jump', () {
    final history = PageHistory();
    history.record(2, 9);
    history.record(9, 20);
    expect(history.back(20), 9);
    expect(history.back(9), 2);
    expect(history.forward(2), 9);
    history.record(9, 3);
    expect(history.canForward, false);
    expect(history.back(3), 9);
  });
}

OpenDocumentTab _tab() {
  final date = DateTime.utc(2026, 12, 1);
  final annotation = StickyNoteAnnotation(
    id: 'note',
    pageNumber: 1,
    colorValue: 0xffddaa33,
    opacity: 1,
    createdAt: date,
    position: const NormPoint(.3, .4),
    content: 'pending',
  );
  return OpenDocumentTab(
    id: 'unit',
    path: 'test-fixture.pdf',
    title: '一份文件名非常长的阅读与批注文档 2026.pdf',
    status: TabStatus.ready,
    initialBundle: DocumentAnnotationBundle(
      annotations: [annotation],
      bookmarks: const [],
      lastPage: 1,
      updatedAt: date,
      pdfDirty: true,
    ),
  );
}

Widget _host(
  _App app,
  OpenDocumentTab tab,
  TargetPlatform platform,
  double scale, [
  List<DisplayFeature> features = const [],
]) {
  return MaterialApp(
    theme: buildLuminaTheme(seed: const Color(0xff0080ff), brightness: Brightness.light).copyWith(platform: platform),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), displayFeatures: features),
      child: child!,
    ),
    home: Scaffold(
      body: ReaderScreen(app: app, tab: tab, isActive: true),
    ),
  );
}
