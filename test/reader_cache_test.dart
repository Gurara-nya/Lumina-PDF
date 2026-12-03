import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/services/page_text_index.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/services/thumbnail_service.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

class _Page extends Fake implements PdfPage {
  _Page(this.pageNumber);
  @override
  final int pageNumber;
  @override
  double get width => 100;
  @override
  double get height => 200;
  @override
  bool get isLoaded => true;
  int calls = 0;
  @override
  Future<PdfPageRawText?> loadText() async {
    calls++;
    if (pageNumber == 1 && calls == 1) throw StateError('transient read');
    return PdfPageRawText('', []);
  }
}

class _Doc extends Fake implements PdfDocument {
  @override
  final List<_Page> pages = List.generate(3, (i) => _Page(i + 1));
}

class _Storage extends StorageService {
  _Storage(this.root);
  final Directory root;
  @override
  Future<Directory> subDir(String name) => Directory(p.join(root.path, name)).create(recursive: true);
}

void main() {
  test('text cache shares pending work, retries failures and evicts the least recently used page', () async {
    final doc = _Doc();
    final cache = DocumentTextCache(doc, maxPages: 2);
    final first = cache.page(1);
    expect(cache.page(1), same(first));
    expect(await first, isNull);
    expect(await cache.warm(1), isNotNull);
    await cache.page(2);
    expect(cache.ready(1), isNotNull);
    await cache.page(3);
    expect(cache.ready(2), isNull);
    expect(cache.ready(1), isNotNull);
    await cache.page(2);
    expect(doc.pages[1].calls, 2);
  });

  test('cover scale bounds extremely tall and wide pages and rejects invalid sizes', () {
    expect(ThumbnailService.renderSize(100, 200, 320), (320, 640));
    expect(ThumbnailService.renderSize(1, 1e200, 320), (1, 1536));
    expect(ThumbnailService.renderSize(1e200, 1, 1e100), (1024, 1));
    expect(ThumbnailService.renderSize(0, 100, 320), isNull);
    expect(ThumbnailService.renderSize(100, double.infinity, 320), isNull);
  });

  test('covers refresh after missing and modified sources and relocation removes disk entries', () async {
    final dir = await Directory.systemTemp.createTemp('lumina-cover-cache-');
    addTearDown(() => dir.delete(recursive: true));
    final storage = _Storage(dir);
    final covers = ThumbnailService(storage);
    final file = File(p.join(dir.path, 'a.pdf'));
    final thumbnails = await storage.subDir('thumbnails');
    Future<File> seed(String data) async {
      await file.writeAsString(data);
      final stat = await file.stat();
      final prefix = StorageService.docKey(file.path).substring(0, 24);
      final name = '${prefix}_1_320_${stat.modified.microsecondsSinceEpoch}_${stat.size}.png';
      return File(p.join(thumbnails.path, name)).writeAsString('existing cover');
    }

    expect(await covers.cover(file.path), isNull);
    final a = await seed('first');
    expect((await covers.cover(file.path))?.path, a.path);
    final b = await seed('replacement');
    expect((await covers.cover(file.path))?.path, b.path);
    await covers.clearForPath(file.path);
    expect(await thumbnails.list().toList(), isEmpty);
  });
}
