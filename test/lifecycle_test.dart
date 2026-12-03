import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/screens/shell.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

/// Real sidecar writes into a temporary folder.
class _DirStorage extends StorageService {
  _DirStorage(this.root);
  final Directory root;

  @override
  Future<Directory> subDir(String name) => Directory(p.join(root.path, name)).create(recursive: true);
}

/// Counts what a flush writes, without touching the disk.
class _CountingStorage extends StorageService {
  var recents = 0, activity = 0;

  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async => recents++;

  @override
  Future<void> saveActivity(Map<String, int> activity) async => this.activity++;

  @override
  Future<DocumentAnnotationBundle?> loadBundleOrNull(String filePath) async => null;
}

DocumentAnnotationBundle _bundle(int n) => DocumentAnnotationBundle(
  annotations: [
    for (var i = 0; i < n; i++)
      TextMarkupAnnotation(
        id: 'm$i',
        pageNumber: 1 + i % 3,
        createdAt: DateTime.utc(2026),
        colorValue: 0xffffd43b,
        opacity: .5,
        author: 'Test',
        markupKind: TextMarkupKind.highlight,
        rects: const [NormRect(.1, .2, .6, .22)],
        quotedText: 'Quote $i',
      ),
  ],
  bookmarks: const [],
  lastPage: n,
  updatedAt: DateTime.utc(2026),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('overlapping saves of one sidecar end with its last version, whole', () async {
    final dir = await Directory.systemTemp.createTemp('lumina-sidecar-');
    addTearDown(() => dir.delete(recursive: true));
    final storage = _DirStorage(dir);
    await Future.wait([for (var i = 1; i <= 12; i++) storage.saveBundle('doc.pdf', _bundle(i))]);
    final loaded = await storage.loadBundleOrNull('doc.pdf');
    expect(loaded, isNotNull);
    expect(loaded!.lastPage, 12);
    expect(loaded.annotations, hasLength(12));
    expect(dir.listSync(recursive: true).where((e) => e.path.endsWith('.tmp')), isEmpty);
  });

  test('flushing saves every reader, the library and the activity, past a failing reader', () async {
    final storage = _CountingStorage();
    final app = AppController(storage: storage);
    addTearDown(app.dispose);
    final saved = <String>[];
    app.registerFlusher('locked', () async => throw const FileSystemException('locked by another program'));
    app.registerFlusher('open', () async => saved.add('open'));
    await app.flushAll();
    expect(saved, ['open']);
    expect(storage.recents, 1);
    expect(storage.activity, 1);
  });

  testWidgets('Android back returns to the library, then a second press saves and exits', (tester) async {
    final storage = _CountingStorage();
    final app = AppController(storage: storage);
    addTearDown(app.dispose);
    final platform = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platform.add(call.method);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLuminaTheme(seed: Colors.blue, brightness: Brightness.light).copyWith(platform: TargetPlatform.android),
        home: AppShell(app: app),
      ),
    );
    app.showPage(ShellPage.annotations);
    await tester.pump();

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(app.page, ShellPage.library, reason: 'back from another page goes to the library first');
    expect(platform, isNot(contains('SystemNavigator.pop')));

    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('再按一次返回键退出'), findsOneWidget);
    expect(platform, isNot(contains('SystemNavigator.pop')), reason: 'one press on the library only warns');

    await tester.pump(const Duration(milliseconds: 600));
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump();
    expect(storage.recents, greaterThanOrEqualTo(1), reason: 'everything pending is saved first');
    expect(platform, contains('SystemNavigator.pop'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
  });
}
