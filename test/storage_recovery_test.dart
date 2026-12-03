import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:path/path.dart' as p;

class _Store extends StorageService {
  _Store(this.dir);
  final Directory dir;

  @override
  Future<Directory> subDir(String name) => Directory(p.join(dir.path, name)).create(recursive: true);

  Future<File> sidecar(String path) async =>
      File(p.join((await subDir('annotations')).path, '${StorageService.docKey(path)}.json'));
}

DocumentAnnotationBundle _bundle(int page) => DocumentAnnotationBundle(
  annotations: const [],
  bookmarks: [DocumentBookmark(id: 'b', pageNumber: page, title: '位置', createdAt: DateTime.utc(2026))],
  lastPage: page,
  updatedAt: DateTime.utc(2026),
);

void main() {
  late Directory root;
  late _Store store;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('lumina-recovery-');
    store = _Store(root);
  });
  tearDown(() => root.delete(recursive: true));

  test('retains exact corrupt bytes and the previous valid generation after another save', () async {
    const path = 'reader.pdf';
    expect((await store.loadBundleResult(path)).status, BundleLoadStatus.missing);
    await store.saveBundle(path, _bundle(2));
    await store.saveBundle(path, _bundle(3));
    final file = await store.sidecar(path);
    final broken = [123, 0xff, 0, 10];
    await file.writeAsBytes(broken);
    final recovered = await store.loadBundleResult(path);
    expect(recovered.status, BundleLoadStatus.recovered);
    expect(recovered.bundle!.lastPage, 2);
    await store.saveBundle(path, _bundle(4));
    expect(await File('${file.path}.corrupt.bak').readAsBytes(), broken);
    expect(jsonDecode(await File('${file.path}.bak').readAsString())['lastPage'], 2);
    expect((await store.loadBundle(path)).lastPage, 4);
    expect(root.listSync(recursive: true).where((e) => e.path.endsWith('.tmp')), isEmpty);
  });

  test('recovers individual records and distinguishes an unreadable bundle with no backup', () async {
    final file = await store.sidecar('partial.pdf');
    final data = _bundle(7).toJson();
    data['bookmarks'] = [
      ...data['bookmarks'],
      {'id': false},
    ];
    data['annotations'] = [
      {'kind': 'unknown'},
    ];
    final original = jsonEncode(data);
    await file.writeAsString(original);
    final partial = await store.loadBundleResult('partial.pdf');
    expect(partial.status, BundleLoadStatus.partial);
    expect(partial.bundle!.bookmarks.single.pageNumber, 7);
    expect(await File('${file.path}.corrupt.bak').readAsString(), original);
    await file.writeAsString('[]');
    final corrupt = await store.loadBundleResult('partial.pdf');
    expect(corrupt.status, BundleLoadStatus.corrupt);
    expect(corrupt.bundle, isNull);
  });

  test('large sidecars preserve recovery information when decoded on a worker', () async {
    final file = await store.sidecar('large.pdf');
    final raw = _bundle(11).toJson();
    raw['annotations'] = [
      {'kind': 'unknown', 'payload': 'x' * (140 * 1024)},
    ];
    await file.writeAsString(jsonEncode(raw));
    final partial = await store.loadBundleResult('large.pdf');
    expect(partial.status, BundleLoadStatus.partial);
    expect(partial.bundle!.bookmarks.single.pageNumber, 11);
    expect(await File('${file.path}.corrupt.bak').length(), await file.length());
  });

  test('migration waits for queued saves, transfers backup bytes and refuses a conflicting target', () async {
    final first = store.saveBundle('old.pdf', _bundle(2));
    final second = store.saveBundle('old.pdf', _bundle(3));
    final moved = store.migrateBundle('old.pdf', 'new.pdf');
    await Future.wait([first, second]);
    expect(await moved, isTrue);
    expect((await store.loadBundle('new.pdf')).lastPage, 3);
    final src = await store.sidecar('old.pdf'), dst = await store.sidecar('new.pdf');
    expect(await File('${dst.path}.bak').readAsBytes(), await File('${src.path}.bak').readAsBytes());
    await store.saveBundle('new.pdf', _bundle(4));
    expect(await store.migrateBundle('old.pdf', 'new.pdf'), isFalse);
    expect((await store.loadBundle('new.pdf')).lastPage, 4);
    expect((await store.loadBundle('old.pdf')).lastPage, 3);
  });

  test('platform keys and legacy lowercase sidecars remain readable', () async {
    final path = p.join(root.path, 'OLD.PDF');
    final key = sha256.convert(utf8.encode(p.normalize(path).toLowerCase())).toString();
    final legacy = File(p.join((await store.subDir('annotations')).path, '$key.json'));
    await legacy.writeAsString(_bundle(8).encode());
    expect(StorageService.docKey(path) == key, Platform.isWindows);
    expect((await store.loadBundle(path)).lastPage, 8);
    await store.saveBundle(path, _bundle(9));
    expect((await store.loadBundle(path)).lastPage, 9);
    if (!Platform.isWindows) {
      await store.saveBundle(path.toLowerCase(), _bundle(10));
      expect((await store.loadBundle(path)).lastPage, 9);
      expect((await store.loadBundle(path.toLowerCase())).lastPage, 10);
    }
  });

  test('a new lowercase sidecar is never mistaken for a mixed-case legacy document', () async {
    final mixed = p.join(root.path, 'Science.PDF');
    await store.saveBundle(mixed.toLowerCase(), _bundle(5));
    final read = await store.loadBundleResult(mixed);
    if (Platform.isWindows) {
      expect(read.bundle!.lastPage, 5);
    } else {
      expect(read.status, BundleLoadStatus.missing);
      await store.saveBundle(mixed, _bundle(6));
      expect((await store.loadBundle(mixed.toLowerCase())).lastPage, 5);
      expect((await store.loadBundle(mixed)).lastPage, 6);
    }
  });
}
