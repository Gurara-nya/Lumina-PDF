import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart' hide PdfAnnotation;

import 'storage_service.dart';

/// Renders and caches small page covers for the library.
class ThumbnailService {
  ThumbnailService(this._storage);

  final StorageService _storage;
  final Map<String, Future<File?>> _pending = {};
  Future<void> _queue = Future.value();

  Future<File?> cover(String pdfPath, {int page = 1, double width = 320}) {
    final key = '$pdfPath#$page#${width.round()}';
    return _pending.putIfAbsent(key, () => _load(pdfPath, page, width));
  }

  void invalidate(String pdfPath) {
    _pending.removeWhere((k, _) => k.startsWith('$pdfPath#'));
  }

  Future<File?> _load(String pdfPath, int page, double width) async {
    final src = File(pdfPath);
    if (!await src.exists()) return null;
    final stat = await src.stat();
    final dir = await _storage.subDir('thumbnails');
    final name = '${StorageService.docKey(pdfPath).substring(0, 24)}_${page}_${width.round()}_${stat.modified.millisecondsSinceEpoch}.png';
    final out = File(p.join(dir.path, name));
    if (await out.exists()) return out;

    // Renders run one at a time so the library never floods PDFium.
    final completer = Completer<File?>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await _render(pdfPath, page, width, out));
      } catch (_) {
        completer.complete(null);
      }
    });
    return completer.future;
  }

  Future<File?> _render(String pdfPath, int pageNumber, double width, File out) async {
    final doc = await PdfDocument.openFile(pdfPath);
    try {
      if (doc.pages.isEmpty) return null;
      final page = doc.pages[(pageNumber - 1).clamp(0, doc.pages.length - 1)];
      final scale = width / page.width;
      final w = (page.width * scale).round();
      final h = (page.height * scale).round();
      final image = await page.renderForDisplay(
        fullWidth: w.toDouble(),
        fullHeight: h.toDouble(),
        width: w,
        height: h,
        backgroundColor: 0xFFFFFFFF,
      );
      if (image == null) return null;
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) return null;
        await out.writeAsBytes(data.buffer.asUint8List(), flush: true);
        return out;
      } finally {
        image.dispose();
      }
    } finally {
      await doc.dispose();
    }
  }
}
