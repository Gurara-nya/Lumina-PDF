import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart' hide PdfAnnotation;

import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/route_motion.dart';
import 'package:lumina_pdf/design/shortcuts.dart';
import 'package:lumina_pdf/design/surface.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/models/preferences.dart';
import 'package:lumina_pdf/models/translation.dart';
import 'package:lumina_pdf/pdf/pdf_annotations.dart';
import 'package:lumina_pdf/screens/reader_screen.dart';
import 'package:lumina_pdf/services/document_file_service.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/services/system_proxy.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:lumina_pdf/state/reader_controller.dart';
import 'package:lumina_pdf/state/translation_controller.dart';
import 'package:lumina_pdf/widgets/reader/reader_chrome.dart';
import 'package:lumina_pdf/widgets/reader/reader_panels.dart';

import 'translation_test.dart' show FakeTranslator, MemoryTranslationStore;

class _MemoryStorage extends StorageService {
  @override
  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) async {}
  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}
}

class _TestApp extends AppController {
  _TestApp()
    : super(
        storage: _MemoryStorage(),
        translation: TranslationController(
          store: MemoryTranslationStore(key: 'sk-macos-test'),
          translator: FakeTranslator(),
        ),
      );

  @override
  List<OpenDocumentTab> get openTabs => [
    const OpenDocumentTab(id: 'slot0', path: 'doc-0.pdf', title: 'Doc 0'),
    const OpenDocumentTab(id: 'slot1', path: 'doc-1.pdf', title: 'Doc 1'),
  ];

  @override
  AppPreferences get prefs => const AppPreferences(autoSaveToPdf: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(LiquidGlassEngine.warmUp);

  testWidgets('Impeller tile carry-over reuses unchanged glass tiles when sibling pane moves', (tester) async {
    const blurredTheme = GlassThemeData(
      brightness: Brightness.light,
      tint: Colors.white,
      tintOpacity: 0.08,
      opaqueColor: Colors.white,
      blurSigma: 12,
      saturation: 1.1,
      refraction: true,
      enabled: true,
    );
    final movingLeft = ValueNotifier<double>(360);
    final hideSecond = ValueNotifier<bool>(false);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildLuminaTheme(seed: const Color(0xff2266aa), brightness: Brightness.light),
        builder: (context, page) => GlassTheme(data: blurredTheme, child: page!),
        home: Scaffold(
          body: RepaintBoundary(
            child: Stack(
              children: [
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Row(
                      children: const [
                        Expanded(child: ColoredBox(color: Color(0xFFD9383A))),
                        Expanded(child: ColoredBox(color: Color(0xFF2563EB))),
                      ],
                    ),
                  ),
                ),
                const Positioned(
                  left: 24,
                  top: 24,
                  width: 120,
                  height: 64,
                  child: LiquidGlass(
                    borderRadius: 20,
                    shadow: GlassShadow.none,
                    child: SizedBox.expand(),
                  ),
                ),
                Positioned(
                  left: 0,
                  top: 360,
                  width: 120,
                  height: 64,
                  child: RepaintBoundary(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: hideSecond,
                      builder: (_, offstage, _) => ValueListenableBuilder<double>(
                        valueListenable: movingLeft,
                        builder: (_, x, child) => Transform.translate(
                          offset: Offset(x, 0),
                          child: Offstage(offstage: offstage, child: child),
                        ),
                        child: const LiquidGlass(
                          borderRadius: 20,
                          shadow: GlassShadow.none,
                          child: SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final reusedBefore = GlassCaptureHost.reusedTiles;
    movingLeft.value = 560;
    await tester.pump();

    if (ui.ImageFilter.isShaderFilterSupported) {
      expect(
        GlassCaptureHost.reusedTiles,
        greaterThan(reusedBefore),
        reason: 'Stationary top-left glass tile should carry over its blurred atlas region on Impeller',
      );
    } else {
      expect(
        GlassCaptureHost.reusedTiles,
        equals(reusedBefore),
        reason: 'Skia skips image-to-image carry-over to avoid retained display-list chains',
      );
    }

    // Putting a glass pane Offstage must cleanly detach its sample without throwing.
    hideSecond.value = true;
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Annotations side panel virtualizes large 600-item lists lazily', (tester) async {
    final created = DateTime.utc(2026, 12, 25);
    final annotations = List<PdfAnnotation>.generate(
      600,
      (i) => TextMarkupAnnotation(
        id: 'ann_$i',
        markupKind: TextMarkupKind.highlight,
        pageNumber: (i ~/ 10) + 1,
        colorValue: 0xFFFFD43B,
        opacity: 0.42,
        createdAt: created,
        rects: const [NormRect(0.1, 0.1, 0.4, 0.04)],
        quotedText: 'Highlight item #$i',
      ),
    );
    final controller = ReaderController(
      filePath: 'large-annotations.pdf',
      title: 'large-annotations.pdf',
      storage: _MemoryStorage(),
      files: DocumentFileService(),
      canWrite: false,
      author: 'Tester',
    );
    await controller.loadPersistedState(
      EmbeddedAnnotations.empty,
      snapshot: DocumentAnnotationBundle(
        annotations: annotations,
        bookmarks: const [],
        lastPage: 1,
        updatedAt: created,
      ),
    );
    controller.openPanel(ReaderPanel.annotations);
    final searcher = PdfTextSearcher(PdfViewerController());
    addTearDown(() {
      searcher.dispose();
      controller.dispose();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildLuminaTheme(seed: const Color(0xff0080ff), brightness: Brightness.light),
        home: Scaffold(
          body: SizedBox(
            width: 328,
            height: 620,
            child: ReaderPanelContent(
              controller: controller,
              document: null,
              outline: const [],
              searcher: searcher,
              onJumpToPage: (_) {},
              onJumpToDest: (_) {},
              onOpenAnnotation: (_) {},
              onExportMarkdown: () {},
              onCopyMarkdown: () {},
              onEditComment: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final mountedCards = find.byType(Panel).evaluate().length;
    expect(mountedCards, greaterThan(3));
    expect(
      mountedCards,
      lessThan(25),
      reason: 'ListView.builder must only inflate visible cards instead of all 600 annotations',
    );
    expect(find.text('“Highlight item #0”'), findsOneWidget);
    expect(find.text('“Highlight item #599”'), findsNothing);
  });

  testWidgets('WidthBuilder ignores height-only resizes and ArrivalCacheExtentBuilder ramps up', (tester) async {
    var builds = 0;
    final boxSize = ValueNotifier<Size>(const Size(400, 700));
    final seenCacheExtents = <double?>[];

    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<Size>(
          valueListenable: boxSize,
          child: WidthBuilder(
            builder: (context, width) {
              builds++;
              return ArrivalCacheExtentBuilder(
                builder: (context, extent) {
                  seenCacheExtents.add(extent);
                  return SizedBox.expand(child: Text('$width:$extent'));
                },
              );
            },
          ),
          builder: (_, size, child) => Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: child,
            ),
          ),
        ),
      ),
    );

    expect(builds, 1);
    expect(seenCacheExtents.first, 0);

    // Let post-frame arrival ramp step 0 -> 140 -> null.
    await tester.pump();
    await tester.pump();
    expect(seenCacheExtents, containsAllInOrder(<double?>[0, 140, null]));

    // Height-only change (e.g. IME keyboard inset / vertical resize) must not rebuild WidthBuilder.
    final beforeHeightResize = builds;
    boxSize.value = const Size(400, 460);
    await tester.pump();
    expect(builds, equals(beforeHeightResize));

    // Horizontal width change must rebuild WidthBuilder exactly once.
    boxSize.value = const Size(520, 460);
    await tester.pump();
    expect(builds, equals(beforeHeightResize + 1));
  });

  test('TranslationController coalesces synchronous SSE delta bursts into one UI notification', () async {
    final translator = FakeTranslator();
    final controller = TranslationController(
      store: MemoryTranslationStore(key: 'sk-burst'),
      translator: translator,
    );
    addTearDown(controller.dispose);
    await controller.load();

    controller.translate('Coalesce streaming deltas');
    expect(translator.streams, hasLength(1));

    var jobNotifications = 0;
    controller.job.addListener(() => jobNotifications++);

    // Emit 10 deltas synchronously in the same event-loop turn.
    final stream = translator.streams.single;
    for (var i = 0; i < 10; i++) {
      stream.add('块$i');
    }
    await Future<void>.delayed(Duration.zero);

    expect(controller.job.value.result, '块0块1块2块3块4块5块6块7块8块9');
    expect(
      jobNotifications,
      equals(1),
      reason: 'Ten deltas arriving in one turn should coalesce into a single ValueNotifier tick',
    );

    await stream.close();
    await Future<void>.delayed(Duration.zero);
    expect(controller.job.value.phase, TranslationPhase.done);
  });

  test('SystemProxy.macosDirective parses scutil --proxy output and bypass rules', () {
    const scutilOutput = '''
<dictionary> {
  ExceptionsList : <array> {
    0 : *.local
    1 : 127.0.0.1
    2 : *.corp.example.com
  }
  ExcludeSimpleHostnames : 1
  HTTPEnable : 1
  HTTPPort : 7890
  HTTPProxy : 127.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 7891
  HTTPSProxy : 127.0.0.1
}
''';

    expect(
      SystemProxy.macosDirective(
        Uri.parse('https://api.openai.com/v1/chat/completions'),
        scutilOutput: scutilOutput,
      ),
      'PROXY 127.0.0.1:7891; DIRECT',
    );
    expect(
      SystemProxy.macosDirective(
        Uri.parse('http://example.org/models'),
        scutilOutput: scutilOutput,
      ),
      'PROXY 127.0.0.1:7890; DIRECT',
    );
    // Bypass rules: localhost, explicit IP, wildcard domain, and simple hostnames.
    expect(
      SystemProxy.macosDirective(Uri.parse('http://localhost:11434/v1'), scutilOutput: scutilOutput),
      'DIRECT',
    );
    expect(
      SystemProxy.macosDirective(Uri.parse('http://127.0.0.1:8080/v1'), scutilOutput: scutilOutput),
      'DIRECT',
    );
    expect(
      SystemProxy.macosDirective(Uri.parse('https://printer.local/ipp'), scutilOutput: scutilOutput),
      'DIRECT',
    );
    expect(
      SystemProxy.macosDirective(Uri.parse('https://llm.corp.example.com/v1'), scutilOutput: scutilOutput),
      'DIRECT',
    );
    expect(
      SystemProxy.macosDirective(Uri.parse('http://intranet-box/v1'), scutilOutput: scutilOutput),
      'DIRECT',
    );

    // Disabled proxy returns DIRECT.
    const disabledOutput = '''
<dictionary> {
  HTTPEnable : 0
  HTTPSEnable : 0
}
''';
    expect(
      SystemProxy.macosDirective(Uri.parse('https://api.openai.com/v1'), scutilOutput: disabledOutput),
      'DIRECT',
    );
  });

  testWidgets('macOS TargetPlatform uses Command (⌘) labels and shortcuts without stealing ⌘Z from text fields', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 820);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final app = _TestApp();
    final date = DateTime.utc(2026, 12, 25);
    final initialNote = StickyNoteAnnotation(
      id: 'seed_note',
      pageNumber: 1,
      colorValue: 0xffddaa33,
      opacity: 1,
      createdAt: date,
      position: const NormPoint(.3, .4),
      content: 'seed',
    );
    final tab = OpenDocumentTab(
      id: 'mac_unit',
      path: 'mac-fixture.pdf',
      title: 'Lumina macOS Design.pdf',
      status: TabStatus.ready,
      initialBundle: DocumentAnnotationBundle(
        annotations: [initialNote],
        bookmarks: const [],
        lastPage: 1,
        updatedAt: date,
        pdfDirty: true,
      ),
    );

    late BuildContext capturedContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLuminaTheme(
          seed: const Color(0xff0080ff),
          brightness: Brightness.light,
        ).copyWith(platform: TargetPlatform.macOS),
        home: Builder(
          builder: (context) {
            capturedContext = context;
            return Scaffold(body: ReaderScreen(app: app, tab: tab, isActive: true));
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(AppShortcuts.isApple(capturedContext), isTrue);
    expect(AppShortcuts.label(capturedContext, 'F'), '⌘F');
    expect(AppShortcuts.label(capturedContext, 'M', shift: true), '⇧⌘M');
    expect(find.byTooltip('搜索 (⌘F)'), findsOneWidget);
    expect(find.byTooltip('添加书签 (⌘B)'), findsOneWidget);

    final rc = tester.widget<ReaderTopBar>(find.byType(ReaderTopBar)).controller;
    expect(rc.isPageBookmarked(1), isFalse);

    // ⌘B toggles the bookmark on macOS.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(rc.isPageBookmarked(1), isTrue);
    expect(find.byTooltip('移除书签 (⌘B)'), findsOneWidget);

    // Add a second annotation so rc.canUndo == true, then open search via ⌘F.
    rc.addAnnotation(
      StickyNoteAnnotation(
        id: 'undoable_note',
        pageNumber: 1,
        colorValue: 0xff22aa66,
        opacity: 1,
        createdAt: date,
        position: const NormPoint(.5, .5),
        content: 'undo target',
      ),
    );
    expect(rc.annotations, hasLength(2));
    expect(rc.canUndo, isTrue);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 240));
    expect(rc.searchActive, isTrue);

    // While the search TextField has focus, ⌘Z must NOT undo the PDF annotation!
    await tester.enterText(find.byType(TextField), 'Liquid Glass');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(rc.annotations, hasLength(2), reason: '⌘Z inside focused TextField must not undo PDF annotations');

    // Close search with Escape, then ⌘Z / ⇧⌘Z must undo and redo the PDF annotation.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(rc.searchActive, isFalse);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(rc.annotations, hasLength(1));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(rc.annotations, hasLength(2));

    // ⌘T toggles the translation overlay on macOS.
    expect(app.translation.open.value, isFalse);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(app.translation.open.value, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    app.dispose();
  });
}
