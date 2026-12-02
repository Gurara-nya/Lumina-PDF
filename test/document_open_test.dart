import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/pdf/pdf_annotations.dart';
import 'package:lumina_pdf/services/document_file_service.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:path/path.dart' as p;

class _Files extends DocumentFileService {
  final started = Completer<void>(), release = Completer<void>();
  final discarded = <String>[];
  var calls = 0;
  @override
  Future<PreparedDocument> prepare(String source) async {
    calls++;
    if (!started.isCompleted) started.complete();
    await release.future;
    return PreparedDocument(
      sourcePath: source,
      renderPath: '$source.view',
      embedded: EmbeddedAnnotations.empty,
      fileSize: 7,
    );
  }

  @override
  Future<bool> isWritable(String path) async => false;
  @override
  Future<void> discardRenderCopy(String path) async {
    discarded.add(path);
  }
}

class _Store extends StorageService {
  var reads = 0;
  @override
  Future<DocumentAnnotationBundle> loadBundle(String filePath) async {
    reads++;
    return DocumentAnnotationBundle(
      annotations: const [],
      bookmarks: const [],
      lastPage: 9,
      updatedAt: DateTime.utc(2026),
    );
  }

  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File file;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lumina-tab-');
    file = await File(p.join(dir.path, 'doc.pdf')).create();
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  test('repeated opens reuse the pending tab, sidecar and render copy', () async {
    final files = _Files(), store = _Store(), app = AppController(storage: store, files: files);
    final first = app.openDocument(file.path, customTitle: 'Document');
    final second = app.openDocument(file.path);
    expect(app.openTabs.length, 1);
    expect(app.openTabs.single.status, TabStatus.preparing);
    await files.started.future;
    files.release.complete();
    final a = await first, b = await second;
    expect(a.id, b.id);
    expect(a.status, TabStatus.ready);
    expect(a.canWrite, false);
    expect(a.initialPage, 9);
    expect(a.initialBundle!.lastPage, 9);
    expect(store.reads, 1);
    expect(files.calls, 1);
    expect(app.recentDocuments.single.path, file.path);
    app.dispose();
  });
  test('closing a pending document reclaims the late copy without reopening it', () async {
    final files = _Files(), app = AppController(storage: _Store(), files: files);
    final pending = app.openDocument(file.path);
    await files.started.future;
    app.closeTab(app.openTabs.single.id);
    files.release.complete();
    final finished = await pending;
    expect(files.discarded, [finished.renderPath]);
    expect(app.openTabs, isEmpty);
    expect(app.recentDocuments, isEmpty);
    app.dispose();
  });
  test('a missing file removes its preparing tab', () async {
    final app = AppController(storage: _Store(), files: _Files());
    await expectLater(app.openDocument(p.join(dir.path, 'absent.pdf')), throwsA(isA<FileSystemException>()));
    expect(app.openTabs, isEmpty);
    expect(app.activeTabId, isNull);
    app.dispose();
  });
}
