import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/screens/annotations_screen.dart';
import 'package:lumina_pdf/screens/library_screen.dart';
import 'package:lumina_pdf/screens/reader_screen.dart';
import 'package:lumina_pdf/services/external_files.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _MemoryStorage extends StorageService {
  final Map<String, DocumentAnnotationBundle> bundles = {};
  List<RecentDocument> recents = [];

  @override
  Future<DocumentAnnotationBundle?> loadBundleOrNull(String filePath) async => bundles[filePath];

  @override
  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) async {
    bundles[filePath] = bundle;
  }

  @override
  Future<List<RecentDocument>> loadRecentDocuments() async => List.of(recents);

  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {
    recents = List.of(docs);
  }

  @override
  Future<Map<String, int>> loadActivity() async => {};

  @override
  Future<void> saveActivity(Map<String, int> activity) async {}
}

class _TestApp extends AppController {
  _TestApp(StorageService storage) : super(storage: storage);

  final List<List<String>> externalBatches = [];
  final List<(String, String)> relocations = [];
  final List<String> registeredLiveTabs = [];
  List<RecentDocument> docs = [];
  final Map<String, DocumentAnnotationBundle> live = {};

  @override
  List<RecentDocument> get recentDocuments => List.unmodifiable(docs);

  @override
  DocumentAnnotationBundle? liveBundleFor(String path) => live[path];

  @override
  void registerLiveBundle(String tabId, DocumentAnnotationBundle Function() getter) {
    registeredLiveTabs.add(tabId);
    super.registerLiveBundle(tabId, getter);
  }

  @override
  Future<bool> relocateRecent(String oldPath, String newPath) async {
    relocations.add((oldPath, newPath));
    return true;
  }

  @override
  Future<List<OpenDocumentTab>> openExternalPaths(List<String> paths) async {
    externalBatches.add(List.of(paths));
    return const [];
  }
}

Widget _wrap(Widget child) => MaterialApp(
  theme: buildLuminaTheme(seed: const Color(0xFF007AFF), brightness: Brightness.light),
  home: Scaffold(body: child),
);

Future<void> _pumpFrames(WidgetTester tester, [int count = 25]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  testWidgets('AnnotationsScreen shows live in-memory marks, matches doc titles, and shows empty search state', (tester) async {
    final storage = _MemoryStorage();
    final app = _TestApp(storage);
    addTearDown(app.dispose);

    const path = r'C:\docs\QuantumMechanics.pdf';
    app.docs = [
      RecentDocument(
        path: path,
        title: 'QuantumMechanics.pdf',
        lastOpenedAt: DateTime(2026, 12, 3),
        annotationCount: 1,
      ),
    ];
    // Not written to disk storage yet — only present in liveBundleFor().
    app.live[path] = DocumentAnnotationBundle(
      annotations: [
        TextMarkupAnnotation(
          id: 'live-hl-1',
          pageNumber: 3,
          colorValue: 0xFFFFD43B,
          opacity: 0.5,
          createdAt: DateTime(2026, 12, 3),
          author: 'Tester',
          markupKind: TextMarkupKind.highlight,
          rects: const [NormRect(0.1, 0.2, 0.5, 0.24)],
          quotedText: 'Wavefunction normalization',
          comment: 'Check boundary condition',
        ),
      ],
      bookmarks: const [],
      lastPage: 3,
      updatedAt: DateTime(2026, 12, 3),
      pdfDirty: true,
    );

    await tester.pumpWidget(_wrap(AnnotationsScreen(app: app)));
    await _pumpFrames(tester);

    // Live in-memory annotation is visible immediately without waiting on disk.
    expect(find.text('QuantumMechanics'), findsOneWidget);
    expect(find.textContaining('Wavefunction normalization'), findsOneWidget);

    // Search by document title matches.
    await tester.enterText(find.byType(TextField), 'quantum');
    await _pumpFrames(tester);
    expect(find.text('QuantumMechanics'), findsOneWidget);
    expect(find.byTooltip('清空搜索'), findsOneWidget);

    // Non-matching query displays a clear empty-search state instead of blank gaps.
    await tester.enterText(find.byType(TextField), 'nonexistent-keyword-xyz');
    await _pumpFrames(tester);
    expect(find.text('没有匹配的批注'), findsOneWidget);

    // Tapping clear restores all annotations.
    await tester.tap(find.byTooltip('清空搜索'));
    await _pumpFrames(tester);
    expect(find.text('QuantumMechanics'), findsOneWidget);
  });

  testWidgets('LibraryScreen offers file relocation when a recent document is missing', (tester) async {
    final storage = _MemoryStorage();
    final app = _TestApp(storage);
    addTearDown(app.dispose);

    final missingPath = p.join(Directory.systemTemp.path, 'lumina_missing_${DateTime.now().microsecondsSinceEpoch}.pdf');
    app.docs = [
      RecentDocument(
        path: missingPath,
        title: 'MovedPaper.pdf',
        lastOpenedAt: DateTime(2026, 12, 3),
        pageCount: 12,
        lastPage: 4,
        annotationCount: 2,
      ),
    ];

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap(LibraryScreen(app: app)));
    await _pumpFrames(tester, 35);

    await tester.tap(find.text('继续阅读').first);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await _pumpFrames(tester, 25);

    expect(find.text('找不到文件'), findsOneWidget);
    expect(find.text('重新定位…'), findsOneWidget);
    expect(find.text('从书架移除'), findsOneWidget);

    await tester.tap(find.text('保留'));
    await _pumpFrames(tester, 25);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
  });

  test('ExternalFiles opens all startup PDF args and receives openFiles/migrated drops', () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    final dir = await Directory.systemTemp.createTemp('lumina_ext_');
    addTearDown(() => dir.delete(recursive: true));
    final pdf1 = File(p.join(dir.path, 'first.pdf'))..writeAsStringSync('%PDF-1.4\n');
    final pdf2 = File(p.join(dir.path, 'second.pdf'))..writeAsStringSync('%PDF-1.4\n');
    final txt = File(p.join(dir.path, 'notes.txt'))..writeAsStringSync('not a pdf');

    final storage = _MemoryStorage();
    final app = _TestApp(storage);
    addTearDown(app.dispose);

    const channel = MethodChannel('lumina/open_file');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getInitialFile') return null;
      return null;
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

    await ExternalFiles.attach(app, [txt.path, pdf1.path, pdf2.path]);
    expect(app.externalBatches, hasLength(1));
    expect(app.externalBatches.first, [pdf1.path, pdf2.path]);

    const codec = StandardMethodCodec();
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      'lumina/open_file',
      codec.encodeMethodCall(MethodCall('openFiles', [pdf2.path, pdf1.path])),
      (_) {},
    );
    expect(app.externalBatches, hasLength(2));
    expect(app.externalBatches.last, [pdf2.path, pdf1.path]);

    await binding.defaultBinaryMessenger.handlePlatformMessage(
      'lumina/open_file',
      codec.encodeMethodCall(MethodCall('openFile', {'path': pdf2.path, 'migratedFrom': pdf1.path})),
      (_) {},
    );
    expect(app.relocations, [(pdf1.path, pdf2.path)]);
    expect(app.externalBatches.last, [pdf2.path]);
  });

  testWidgets('Preparing ReaderScreen does not register an empty live bundle before state loads', (tester) async {
    final storage = _MemoryStorage();
    final app = _TestApp(storage);
    addTearDown(app.dispose);

    const tab = OpenDocumentTab(
      id: 'prep-tab',
      path: r'C:\docs\Preparing.pdf',
      title: 'Preparing.pdf',
      status: TabStatus.preparing,
    );
    await tester.pumpWidget(_wrap(ReaderScreen(tab: tab, app: app, isActive: true)));
    await _pumpFrames(tester, 10);

    expect(app.registeredLiveTabs, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 250));
  });
}
