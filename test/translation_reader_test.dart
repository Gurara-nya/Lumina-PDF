import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/models/preferences.dart';
import 'package:lumina_pdf/models/translation.dart';
import 'package:lumina_pdf/screens/reader_screen.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:lumina_pdf/state/translation_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import 'translation_test.dart' show FakeTranslator, MemoryTranslationStore;

const _frame = Duration(milliseconds: 16);

class _Storage extends StorageService {
  @override
  Future<DocumentAnnotationBundle?> loadBundleOrNull(String filePath) async => null;

  @override
  Future<DocumentAnnotationBundle> loadBundle(String filePath) async => DocumentAnnotationBundle.empty();

  @override
  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) async {}

  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}
}

class _App extends AppController {
  _App(TranslationController translation) : super(storage: _Storage(), translation: translation);

  @override
  AppPreferences get prefs => const AppPreferences(autoSaveToPdf: false);
}

Future<void> _frames(WidgetTester tester, [int n = 20]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(_frame);
  }
}

final _header = find.byKey(const ValueKey('translation-header'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => pdfrxInitialize());

  late FakeTranslator translator;
  late TranslationController translation;
  late _App app;
  late Directory dir;

  setUp(() async {
    translator = FakeTranslator();
    translation = TranslationController(
      store: MemoryTranslationStore(key: 'sk-test'),
      translator: translator,
    );
    await translation.load();
    app = _App(translation);
  });

  Future<OpenDocumentTab> tabWithPdf(WidgetTester tester) async {
    final path = (await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('lumina_translation');
      final file = File(p.join(dir.path, 'sample.pdf'));
      await file.writeAsBytes(_pdf());
      return file.path;
    }))!;
    // PDFium may still hold the file for a moment after the reader goes.
    addTearDown(() => tester.runAsync(() => dir.delete(recursive: true).catchError((Object _) => dir)));
    return OpenDocumentTab(
      id: 'translation',
      path: path,
      title: 'sample.pdf',
      renderPath: path,
      status: TabStatus.ready,
      initialBundle: DocumentAnnotationBundle.empty(),
      canWrite: false,
    );
  }

  Widget host(OpenDocumentTab tab) => MaterialApp(
    theme: buildLuminaTheme(
      seed: const Color(0xff0080ff),
      brightness: Brightness.light,
    ).copyWith(platform: TargetPlatform.windows),
    home: Scaffold(
      body: ReaderScreen(app: app, tab: tab, isActive: true),
    ),
  );

  testWidgets('selecting text with the mouse translates it beside the selection; deselecting closes it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tab = await tabWithPdf(tester);
    await tester.pumpWidget(host(tab));
    PdfViewerController? viewer;
    for (var i = 0; i < 150; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      final found = find.byType(PdfViewer);
      if (found.evaluate().isNotEmpty) viewer = tester.widget<PdfViewer>(found).controller;
      if (viewer != null && viewer.isReady) break;
    }
    expect(viewer?.isReady, isTrue, reason: 'the sample PDF opens');
    final document = viewer!.document;
    final text = (await tester.runAsync(() => PdfPageTextCache.forDocument(document).load(document.pages.first)))!;
    await _frames(tester, 30);
    Offset at(int index) => viewer!.documentToGlobal(
      text.charRects[index]
          .toRectInDocument(page: document.pages.first, pageRect: viewer.layout.pageLayouts.first)
          .center,
    )!;

    final from = text.fullText.indexOf('line 2 of');
    final to = text.fullText.indexOf('selection', from) + 8;
    final mouse = await tester.startGesture(at(from), kind: PointerDeviceKind.mouse);
    for (final i in [from + 4, from + 12, to]) {
      await mouse.moveTo(at(i));
      await tester.pump(_frame);
    }
    expect(_header, findsNothing, reason: 'nothing is translated while the button is held');
    await mouse.up();
    await _frames(tester, 25);
    expect(translator.requests, hasLength(1), reason: 'the settled selection is translated by itself');
    expect(translator.requests.single.text, 'line 2 of the selection');
    expect(translator.requests.single.target, TranslationLanguage.zhHans);
    expect(_header, findsOneWidget);

    translator.streams.single.add('选区示例的第 2 行');
    await _frames(tester, 10);
    expect(find.textContaining('选区示例的第 2 行'), findsOneWidget);
    final window = tester.getRect(find.ancestor(of: _header, matching: find.byType(LiquidGlass)).first);
    expect(window.top, greaterThan(at(from).dy), reason: 'it opens below the selected line');

    // Ctrl+T on the same selection asks for nothing new.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _frames(tester, 3);
    expect(translator.requests, hasLength(1));

    // A click elsewhere on the page (its empty left margin) clears the
    // selection, and the window goes.
    final page = viewer.layout.pageLayouts.first;
    final empty = viewer.documentToGlobal(Offset(page.left + page.width * .03, page.top + page.height * .5))!;
    expect(tester.getSize(find.byType(ReaderScreen)).contains(empty), isTrue);
    await tester.tapAt(empty, kind: PointerDeviceKind.mouse);
    await _frames(tester, 60);
    expect(translation.open.value, isFalse);
    expect(_header, findsNothing);

    await tester.pumpWidget(const SizedBox());
    // Reading position and activity are saved a few seconds after the last page turn.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a docked translation window makes room beside the page; Ctrl+T toggles it', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tab = await tabWithPdf(tester);
    await tester.pumpWidget(host(tab));
    await _frames(tester, 20);
    Rect page() => tester.getRect(
      find
          .descendant(of: find.byKey(const ValueKey('reader-viewport-motion')), matching: find.byType(RepaintBoundary))
          .first,
    );
    final before = page();
    expect(before.right, closeTo(1200, 1));

    // Ctrl+T with nothing selected opens a window that stays.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _frames(tester, 30);
    expect(translation.open.value, isTrue);
    expect(translation.layout.value.stays, isTrue);
    expect(find.text('在 PDF 中选中文字，译文会显示在这里'), findsOneWidget);

    translation.dockTo(TranslationDock.right);
    await _frames(tester, 60);
    final docked = page();
    final window = tester.getRect(find.ancestor(of: _header, matching: find.byType(LiquidGlass)).first);
    expect(docked.right, lessThanOrEqualTo(window.left), reason: 'the page ends where the docked window begins');
    expect(window.right, closeTo(1200 - 14, 1));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _frames(tester, 60);
    expect(translation.open.value, isFalse);
    expect(page().right, closeTo(1200, 1), reason: 'closing gives the room back');

    await tester.pumpWidget(const SizedBox());
    // Reading position and activity are saved a few seconds after the last page turn.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('on a phone a bottom dock covers the page instead of shrinking it', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tab = await tabWithPdf(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLuminaTheme(
          seed: const Color(0xff0080ff),
          brightness: Brightness.light,
        ).copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: ReaderScreen(app: app, tab: tab, isActive: true),
        ),
      ),
    );
    await _frames(tester, 20);
    Rect page() => tester.getRect(
      find
          .descendant(of: find.byKey(const ValueKey('reader-viewport-motion')), matching: find.byType(RepaintBoundary))
          .first,
    );
    final before = page();
    translation.dockTo(TranslationDock.bottom);
    translation.show();
    await _frames(tester, 60);
    final window = tester.getRect(find.ancestor(of: _header, matching: find.byType(LiquidGlass)).first);
    expect(window.bottom, greaterThan(800), reason: 'docked along the bottom');
    expect(window.width, greaterThan(360));
    expect(page(), before, reason: 'the page keeps its size (and its zoom) under the dock');
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
    expect(viewer.params.boundaryMargin!.bottom, greaterThan(860 - window.top), reason: 'and scrolls clear of it');

    await tester.pumpWidget(const SizedBox());
    // Reading position and activity are saved a few seconds after the last page turn.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('page keys work as soon as a document opens; a double click selects and translates a word', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tab = await tabWithPdf(tester);
    await tester.pumpWidget(host(tab));
    PdfViewerController? viewer;
    for (var i = 0; i < 150; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      final found = find.byType(PdfViewer);
      if (found.evaluate().isNotEmpty) viewer = tester.widget<PdfViewer>(found).controller;
      if (viewer != null && viewer.isReady) break;
    }
    expect(viewer?.isReady, isTrue);
    await _frames(tester, 10);
    expect(viewer!.pageNumber, 1);

    // No click first: the page already has the keyboard.
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await _frames(tester, 30);
    expect(viewer.pageNumber, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await _frames(tester, 30);
    expect(viewer.pageNumber, 1);

    final document = viewer.document;
    final text = (await tester.runAsync(() => PdfPageTextCache.forDocument(document).load(document.pages.first)))!;
    Offset at(int index) => viewer!.documentToGlobal(
      text.charRects[index]
          .toRectInDocument(page: document.pages.first, pageRect: viewer.layout.pageLayouts.first)
          .center,
    )!;
    final word = text.fullText.indexOf('selection') + 3;
    await tester.tapAt(at(word), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(at(word), kind: PointerDeviceKind.mouse);
    await _frames(tester, 40);
    expect(viewer.textSelectionDelegate.hasSelectedText, isTrue, reason: 'the word under the pointer is selected');
    expect(translator.requests, isNotEmpty);
    expect(translator.requests.last.text, 'selection');
    expect(translator.requests.last.isTerm, isTrue, reason: 'a single word is answered like a dictionary entry');

    await tester.pumpWidget(const SizedBox());
    // Reading position and activity are saved a few seconds after the last page turn.
    await tester.pump(const Duration(seconds: 5));
  });
}

/// Pages of monospaced lines, 30 points apart.
Uint8List _pdf({int pages = 2, int lines = 12}) {
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [${List.generate(pages, (i) => '${4 + i * 2} 0 R').join(' ')}] /Count $pages >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>',
  ];
  for (var page = 1; page <= pages; page++) {
    final content = StringBuffer('BT /F1 14 Tf 30 TL 40 540 Td ');
    for (var line = 1; line <= lines; line++) {
      content.write('(Page $page line $line of the selection sample) Tj T* ');
    }
    content.write('ET');
    objects
      ..add(
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 420 600] '
        '/Resources << /Font << /F1 3 0 R >> >> /Contents ${objects.length + 2} 0 R >>',
      )
      ..add('<< /Length ${content.length} >>\nstream\n$content\nendstream');
  }
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    out.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF');
  return Uint8List.fromList(ascii.encode(out.toString()));
}
