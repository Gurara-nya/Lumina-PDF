import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/pdf/pdf_annotations.dart';
import 'package:lumina_pdf/services/document_file_service.dart';
import 'package:lumina_pdf/services/external_files.dart';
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
  test('CLI flags and PaperBase handoff ticket deliver page, quote and native marks to AppController', () async {
    ExternalFiles.handoffFile.writeAsStringSync(
      jsonEncode({
        'path': p.canonicalize(file.path),
        'timestampMs': DateTime.now().millisecondsSinceEpoch,
        'page': 14,
        'quote': 'paragraph-sized passages recover the most evidence',
        'marks': [
          {
            'id': 'pb-h-1',
            'pageNumber': 14,
            'quote': 'paragraph-sized passages recover the most evidence',
            'colorValue': 0xFFFFD43B,
          },
        ],
      }),
    );

    final parsed = ExternalFiles.parseCliArgs([file.path]);
    expect(parsed.length, 1);
    expect(parsed.single.page, 14);
    expect(
      parsed.single.quote,
      'paragraph-sized passages recover the most evidence',
    );
    expect(parsed.single.paperbaseMarks.single['id'], 'pb-h-1');
    expect(ExternalFiles.handoffFile.existsSync(), isFalse);

    final cliParsed = ExternalFiles.parseCliArgs([
      '--page=7',
      '--quote=reranking reverses the recommendation',
      file.path,
    ]);
    expect(cliParsed.single.page, 7);
    expect(cliParsed.single.quote, 'reranking reverses the recommendation');

    final files = _Files(), app = AppController(storage: _Store(), files: files);
    String? mirroredPath;
    String? mirroredUri;
    files.contentUriWriter = (localPath, uri) async {
      mirroredPath = localPath;
      mirroredUri = uri;
      return true;
    };
    final opening = app.openExternalRequests([
      ExternalOpenRequest(
        path: file.path,
        writableUri: 'content://com.paperbase.paper_base.fileprovider/files/p1.pdf',
        page: 7,
        quote: 'reranking reverses the recommendation',
        paperbaseMarks: parsed.single.paperbaseMarks,
      ),
    ]);
    await files.started.future;
    files.release.complete();
    final opened = await opening;
    expect(opened.single.initialPage, 7);
    final jump = app.takeExternalJump(opened.single.id);
    expect(jump, isNotNull);
    expect(jump!.page, 7);
    expect(jump.quote, 'reranking reverses the recommendation');
    expect(jump.marks.single['id'], 'pb-h-1');
    expect(app.takeExternalJump(opened.single.id), isNull);

    // Verify writable content:// registration mirrors saves back cleanly when
    // saving a valid minimal PDF.
    final pdfBytes = Uint8List.fromList(
      latin1.encode(
        '%PDF-1.4\n'
        '1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n'
        '2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n'
        '3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >> endobj\n'
        'xref\n0 4\n'
        '0000000000 65535 f \n'
        '0000000009 00000 n \n'
        '0000000058 00000 n \n'
        '0000000115 00000 n \n'
        'trailer << /Size 4 /Root 1 0 R >>\n'
        'startxref\n186\n%%EOF\n',
      ),
    );
    await file.writeAsBytes(pdfBytes, flush: true);
    await files.revert(file.path);
    expect(p.canonicalize(mirroredPath!), p.canonicalize(file.path));
    expect(
      mirroredUri,
      'content://com.paperbase.paper_base.fileprovider/files/p1.pdf',
    );
    app.dispose();
  });
}
