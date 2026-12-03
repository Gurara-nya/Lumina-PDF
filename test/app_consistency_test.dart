import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/models/preferences.dart';
import 'package:lumina_pdf/pdf/pdf_annotations.dart';
import 'package:lumina_pdf/services/document_file_service.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:path/path.dart' as p;

class _Store extends StorageService {
  _Store(this.dir);
  final Directory dir;
  List<RecentDocument> saved = [];
  bool failSave = false;
  bool failCoverCleanup = false;

  @override
  Future<Directory> subDir(String name) async {
    if (name == 'thumbnails' && failCoverCleanup) throw const FileSystemException('locked cover');
    return Directory(p.join(dir.path, name)).create(recursive: true);
  }

  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {
    if (failSave) throw const FileSystemException('locked');
    saved = List.of(docs);
  }

  @override
  Future<void> savePreferences(AppPreferences v) async {}
}

class _Files extends DocumentFileService {
  final opened = <String>[];
  final copied = <List<PdfAnnotation>>[];
  bool failCopy = false;

  @override
  Future<PreparedDocument> prepare(String path) async {
    opened.add(path);
    return PreparedDocument(
      sourcePath: path,
      renderPath: '$path.view',
      embedded: EmbeddedAnnotations.empty,
      fileSize: 3,
      sourceSignature: 'signature',
    );
  }

  @override
  Future<bool> isWritable(String path) async => false;
  @override
  Future<String> shareCopy(
    String sourcePath,
    List<PdfAnnotation> annotations, {
    required String author,
    required String fileName,
    Map<String, String> quotes = const {},
  }) async {
    if (failCopy) throw const FileSystemException('locked');
    copied.add(annotations);
    return '$sourcePath.shared';
  }
}

DocumentAnnotationBundle _snapshot({bool dirty = true, bool detached = false}) => DocumentAnnotationBundle(
  annotations: const [],
  bookmarks: const [],
  lastPage: 7,
  updatedAt: DateTime.utc(2026),
  pdfDirty: dirty,
  detached: detached,
);

void main() {
  late Directory root;
  late _Store storage;
  late _Files files;
  late AppController app;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('lumina-app-state-');
    storage = _Store(root);
    files = _Files();
    app = AppController(storage: storage, files: files);
  });
  tearDown(() async {
    app.dispose();
    await root.delete(recursive: true);
  });

  test('pins precede other titles and progress, and an open tab follows a library rename', () async {
    final path = p.join(root.path, 'snippet.pdf');
    await File(path).writeAsString('abc');
    final tab = await app.openDocument(path);
    expect(tab.sourceSignature, 'signature');
    await app.renameRecent(path, ' Z ');
    expect(app.openTabs.single.title, 'Z');
    await app.togglePinRecent(path);
    await app.restoreRecent(
      RecentDocument(path: 'other.pdf', title: 'A', lastOpenedAt: DateTime.now(), pageCount: 5, lastPage: 4),
    );
    for (final sort in [LibrarySort.name, LibrarySort.progress]) {
      await app.updatePrefs((p) => p.copyWith(librarySort: sort));
      expect(app.libraryView().first.path, path);
    }
  });

  test('shares live deletions and reports a failed annotated copy explicitly', () async {
    final path = p.join(root.path, 'shared.pdf');
    await File(path).writeAsString('abc');
    final tab = await app.openDocument(path);
    var current = _snapshot();
    app.registerLiveBundle(tab.id, () => current);
    expect(app.liveBundleFor(path), same(current));
    final result = await app.prepareShareablePdf(path, title: 'title');
    expect(result, (path: '$path.shared', usedFallback: false, error: null));
    expect(files.copied.single, isEmpty);
    current = _snapshot(dirty: false, detached: true);
    files.failCopy = true;
    final fallback = await app.prepareShareablePdf(path, title: 'title');
    expect(fallback.path, path);
    expect(fallback.usedFallback, isTrue);
    expect(fallback.error, contains('locked'));
    app.unregisterLiveBundle(tab.id);
    expect(app.liveBundleFor(path), isNull);
    expect(await app.shareablePdf(path, title: 'title'), path);
  });

  test('relocation keeps notes, updates the active reader identity, size and path, and removes thumbnails', () async {
    final old = p.join(root.path, 'source.pdf'), moved = p.join(root.path, 'moved.pdf');
    await File(old).writeAsString('abc');
    final tab = await app.openDocument(old, customTitle: 'notes');
    await storage.saveBundle(old, _snapshot(dirty: false));
    app.registerLiveBundle(tab.id, () => _snapshot());
    final prefix = StorageService.docKey(old).substring(0, 24);
    final cover = File(p.join((await storage.subDir('thumbnails')).path, '${prefix}_1_100_100.png'));
    await cover.writeAsBytes([1]);
    expect(await app.relocateRecent(old, moved), isFalse);
    await File(old).rename(moved);
    expect(await app.relocateRecent(old, moved), isTrue);
    expect(app.activeTab!.id, isNot(tab.id));
    expect(app.activeTab!.path, moved);
    expect(app.activeTab!.initialBundle!.pdfDirty, isTrue);
    expect((await storage.loadBundle(old)).pdfDirty, isTrue);
    expect(app.recentDocuments.single.title, 'notes');
    expect(storage.saved.single.path, moved);
    expect(storage.saved.single.fileSizeBytes, 3);
    expect(await cover.exists(), isFalse);
  });

  test('relocation waits for a reader flusher and succeeds with a locked cover', () async {
    final old = p.join(root.path, 'one.pdf'), moved = p.join(root.path, 'two.pdf');
    await File(old).writeAsString('abc');
    final tab = await app.openDocument(old);
    app.registerFlusher(tab.id, () async {
      await storage.saveBundle(old, _snapshot());
    });
    await File(old).rename(moved);
    storage.failCoverCleanup = true;
    expect(await app.relocateRecent(old, moved), isTrue);
    expect(app.activeTab!.initialBundle!.lastPage, 7);
    expect((await storage.loadBundle(moved)).pdfDirty, isTrue);
  });

  test('relocating a closed recent survives a failed library save and a retry', () async {
    final old = p.join(root.path, 'gone.pdf'), moved = p.join(root.path, 'moved.pdf');
    await File(moved).writeAsString('moved');
    await app.restoreRecent(RecentDocument(path: old, title: 'Document', lastOpenedAt: DateTime.now()));
    await storage.saveBundle(old, _snapshot());
    storage.failSave = true;
    await expectLater(app.relocateRecent(old, moved), throwsA(isA<FileSystemException>()));
    expect(app.recentDocuments.single.path, old);
    storage.failSave = false;
    expect(await app.relocateRecent(old, moved), isTrue);
    expect(app.recentDocuments.single.fileSizeBytes, 5);
    expect((await storage.loadBundle(moved)).lastPage, 7);
  });

  test('managed imports deduplicate content and retain edits across picker cache deletion', () async {
    final a = File(p.join(root.path, 'first.pdf')), b = File(p.join(root.path, 'another-name.pdf'));
    await a.writeAsString('original');
    await b.writeAsString('original');
    final paths = await Future.wait([app.importPickedPdf(a.path), app.importPickedPdf(b.path)]);
    expect(paths.toSet(), hasLength(1));
    final managed = File(paths.first);
    await managed.writeAsString('with local marks');
    await a.delete();
    expect(await app.importPickedPdf(b.path), managed.path);
    expect(await managed.readAsString(), 'with local marks');
    await b.writeAsString('other content');
    expect(await app.importPickedPdf(b.path), isNot(managed.path));
    expect(managed.parent.listSync().where((file) => file.path.endsWith('.tmp')), isEmpty);
  });

  test('opening a batch continues past missing files and reuses normalized duplicates', () async {
    final first = p.join(root.path, '文档 a.pdf'), second = p.join(root.path, 'b.PDF');
    await File(first).create();
    await File(second).create();
    final tabs = await app.openExternalPaths([
      'readme.txt',
      first,
      p.join(root.path, '.', p.basename(first)),
      'absent.pdf',
      second,
    ]);
    expect(tabs.map((tab) => tab.path), [first, second]);
    expect(files.opened, [first, second]);
    expect(app.activeTab!.id, tabs.last.id);
  });
}
