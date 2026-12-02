import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/colors.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/shapes.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/pdf/pdf_annotations.dart';
import 'package:lumina_pdf/screens/annotations_screen.dart';
import 'package:lumina_pdf/services/document_file_service.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _Files extends DocumentFileService {
  @override
  Future<PreparedDocument> prepare(String source) async =>
      PreparedDocument(sourcePath: source, renderPath: '$source.view', embedded: EmbeddedAnnotations.empty, fileSize: 7);

  @override
  Future<bool> isWritable(String path) async => false;

  @override
  Future<void> discardRenderCopy(String path) async {}
}

class _Store extends StorageService {
  final bundles = <String, DocumentAnnotationBundle>{};

  @override
  Future<DocumentAnnotationBundle?> loadBundleOrNull(String filePath) async => bundles[filePath];

  @override
  Future<DocumentAnnotationBundle> loadBundle(String filePath) async =>
      bundles[filePath] ?? DocumentAnnotationBundle.empty();

  @override
  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) async {}

  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}
}

TextMarkupAnnotation _mark(String id, int page, {String comment = ''}) => TextMarkupAnnotation(
  id: id,
  pageNumber: page,
  createdAt: DateTime.utc(2026),
  colorValue: 0xffffd43b,
  opacity: .5,
  author: 'Test',
  markupKind: TextMarkupKind.highlight,
  rects: const [NormRect(.1, .25, .5, .27)],
  quotedText: 'Quoted text on page $page',
  comment: comment,
);

DocumentAnnotationBundle _bundle(List<PdfAnnotation> annotations) =>
    DocumentAnnotationBundle(annotations: annotations, bookmarks: const [], lastPage: 1, updatedAt: DateTime.utc(2026));

Widget _wrap(Widget child) {
  final theme = buildLuminaTheme(brightness: Brightness.light, seed: AccentPreset.values.first.color);
  return MaterialApp(
    theme: theme,
    home: GlassTheme(
      data: GlassThemeData.fromScheme(theme.colorScheme, opaqueColor: theme.colorScheme.surfaceContainerHigh),
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('lumina-workspace-'));
  tearDown(() async => dir.delete(recursive: true));

  Future<String> pdf(String name) async => (await File(p.join(dir.path, name)).create()).path;

  test('leaving a reader opened from the annotations list returns to that list', () async {
    final store = _Store(), app = AppController(storage: store, files: _Files());
    final path = await pdf('notes.pdf');
    store.bundles[path] = _bundle([_mark('a', 1), _mark('b', 7)]);
    app.showPage(ShellPage.annotations);
    final tab = await app.openDocument(path, focusAnnotation: 'b', focusPage: 7);
    expect(tab.initialPage, 7, reason: 'the reader starts on the annotation\'s page');
    expect(app.activeTabId, tab.id);
    expect(app.takeFocus(tab.id), 'b');
    expect(app.takeFocus(tab.id), isNull, reason: 'the reveal is handed out once');
    app.leaveReader();
    expect(app.activeTabId, isNull);
    expect(app.page, ShellPage.annotations);
    expect(app.openTabs, hasLength(1), reason: 'the document stays open in the background');
    // Reopening the open document from another mark reveals that one.
    await app.openDocument(path, focusAnnotation: 'a', focusPage: 1);
    expect(app.activeTabId, tab.id);
    expect(app.takeFocus(tab.id), 'a');
    app.dispose();
  });

  test('reading statistics notify the library, and the shelf only when no reader covers it', () async {
    final store = _Store(), app = AppController(storage: store, files: _Files());
    final path = await pdf('stats.pdf');
    await app.restoreRecent(RecentDocument(path: path, title: 'Stats', lastOpenedAt: DateTime.utc(2026), pageCount: 3));
    final fired = <String>[];
    app.settings.addListener(() => fired.add('settings'));
    app.workspace.addListener(() => fired.add('workspace'));
    app.library.addListener(() => fired.add('library'));
    app.shelf.addListener(() => fired.add('shelf'));
    await app.updateDocumentStats(filePath: path, annotationCount: 2);
    expect(fired, ['library', 'shelf']);
    fired.clear();
    await app.openDocument(path);
    fired.clear();
    await app.updateDocumentStats(filePath: path, annotationCount: 3);
    expect(fired, ['library'], reason: 'the bookshelf behind the reader does not rebuild');
    fired.clear();
    app.leaveReader();
    expect(fired, ['workspace']);
    app.dispose();
  });

  test('sidecar text matches the bundle JSON and follows edited marks', () {
    final marks = [
      _mark('a', 1, comment: 'first'),
      InkAnnotation(
        id: 'ink',
        pageNumber: 2,
        colorValue: 0xff2563eb,
        opacity: 1,
        createdAt: DateTime.utc(2026),
        points: const [NormPoint(.1, .2, pressure: .5), NormPoint(.3, .4)],
        strokeWidth: 2.6,
        isHighlighter: false,
      ),
    ];
    final bundle = DocumentAnnotationBundle(
      annotations: marks,
      bookmarks: [DocumentBookmark(id: 'bm', pageNumber: 2, title: 'Two', createdAt: DateTime.utc(2026))],
      lastPage: 2,
      updatedAt: DateTime.utc(2026, 3),
      embeddedHash: 'hash',
      pdfDirty: true,
      layoutMode: 'continuous',
    );
    expect(jsonDecode(bundle.encode()), jsonDecode(jsonEncode(bundle.toJson())));
    final edited = _bundle([marks.first.copyWithCommon(comment: 'changed'), marks.last]);
    final decoded = DocumentAnnotationBundle.fromJson(jsonDecode(edited.encode()) as Map<String, dynamic>);
    expect(decoded.annotations.first.comment, 'changed');
    expect(decoded.annotations.last, isA<InkAnnotation>());
    expect((decoded.annotations.last as InkAnnotation).points.first.pressure, .5);
  });

  testWidgets('returning from a mark keeps the annotations list where it was', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 700);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _Store(), app = AppController(storage: store, files: _Files());
    addTearDown(app.dispose);
    final paths = <String>[];
    await tester.runAsync(() async {
      for (var i = 0; i < 6; i++) {
        final path = await pdf('doc-$i.pdf');
        paths.add(path);
        store.bundles[path] = _bundle([for (var k = 1; k <= 4; k++) _mark('d$i-$k', k, comment: 'Note $k of document $i')]);
        await app.restoreRecent(
          RecentDocument(path: path, title: 'Document $i', lastOpenedAt: DateTime.utc(2026, 1, 10 - i), pageCount: 9),
        );
      }
    });
    app.showPage(ShellPage.annotations);
    await tester.pumpWidget(_wrap(AnnotationsScreen(app: app)));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    scroll.jumpTo(700);
    await tester.pump();
    Map<int, double> titles() => {
      for (var i = 0; i < 6; i++)
        if (find.text('Document $i').evaluate().isNotEmpty) i: tester.getTopLeft(find.text('Document $i')).dy,
    };
    final before = titles();
    expect(before.length, greaterThanOrEqualTo(2));
    expect(before.containsKey(0), isFalse, reason: 'the list is scrolled past its first document');

    // Open the fourth document from one of its marks, then come back.
    await tester.runAsync(() => app.openDocument(paths[3], customTitle: 'Document 3', focusAnnotation: 'd3-2', focusPage: 2));
    await tester.pump();
    expect(app.recentDocuments.first.path, paths[3], reason: 'opening moves it to the front of the library');
    app.leaveReader();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(app.page, ShellPage.annotations);
    expect(scroll.pixels, 700);
    expect(titles(), before, reason: 'every document stays where it was');
    expect(find.byType(MorphLoader), findsNothing, reason: 'the refresh happens in place');
    expect(tester.takeException(), isNull);
  });
}
