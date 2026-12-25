import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart' hide PdfAnnotation;

import 'storage_service.dart';

/// Renders and caches small page covers for the library.
class ThumbnailService {
  ThumbnailService(this._storage);

  final StorageService _storage;
  static const _verifyTtl = Duration(seconds: 15);
  final Map<String, Future<File?>> _pending = {};
  final _cached = <String, ({int modified, int bytes, File file, DateTime verifiedAt})>{};
  Future<void> _queue = Future.value();

  Future<File?> cover(String pdfPath, {int page = 1, double width = 320}) {
    if (!width.isFinite || width <= 0) return Future.value(null);
    final target = width.clamp(1, 1024).round();
    final key = '$pdfPath#$page#$target';
    final pending = _pending[key];
    if (pending != null) return pending;
    final future = _load(key, pdfPath, page, target.toDouble());
    _pending[key] = future;
    return future.whenComplete(() {
      if (identical(_pending[key], future)) _pending.remove(key);
    });
  }

  /// The cover last made for these arguments, if any, without checking that
  /// it is still current: what to show at once while [cover] confirms it.
  File? peek(String pdfPath, {int page = 1, double width = 320}) {
    if (!width.isFinite || width <= 0) return null;
    return _cached['$pdfPath#$page#${width.clamp(1, 1024).round()}']?.file;
  }

  void invalidate(String pdfPath) {
    _cached.removeWhere((k, _) => k.startsWith('$pdfPath#'));
  }

  Future<void> clearForPath(String pdfPath) async {
    final prefix = '${StorageService.docKey(pdfPath).substring(0, 24)}_';
    await Future.wait([for (final e in _pending.entries) if (e.key.startsWith('$pdfPath#')) e.value]);
    invalidate(pdfPath);
    await _dropStale(await _storage.subDir('thumbnails'), prefix, '');
  }

  Future<File?> _load(String key, String pdfPath, int page, double width) async {
    final src = File(pdfPath);
    final stat = await src.stat();
    final cached = _cached.remove(key);
    if (stat.type != FileSystemEntityType.file) return null;
    final modified = stat.modified.microsecondsSinceEpoch;
    if (cached != null &&
        cached.modified == modified &&
        cached.bytes == stat.size &&
        (DateTime.now().difference(cached.verifiedAt) < _verifyTtl || await cached.file.exists())) {
      _cached[key] = (modified: cached.modified, bytes: cached.bytes, file: cached.file, verifiedAt: DateTime.now());
      return cached.file;
    }
    final dir = await _storage.subDir('thumbnails');
    final prefix = '${StorageService.docKey(pdfPath).substring(0, 24)}_${page}_${width.round()}_';
    final name = '$prefix${modified}_${stat.size}.png';
    final out = File(p.join(dir.path, name));
    if (!await out.exists()) {
      // Serialize native renders, including cleanup before the next render.
      final render = _queue.then((_) async {
        final result = await _render(pdfPath, page, width, out);
        if (result != null) await _dropStale(dir, prefix, name);
        return result;
      });
      _queue = render.then<void>((_) {}, onError: (Object _) {});
      try {
        if (await render == null) return null;
      } catch (_) {
        return null;
      }
    }
    _cached[key] = (modified: modified, bytes: stat.size, file: out, verifiedAt: DateTime.now());
    if (_cached.length > 128) _cached.remove(_cached.keys.first);
    return out;
  }

  /// Writing marks into a PDF changes its date, and with it the cover's name:
  /// the covers of its earlier versions would otherwise pile up.
  Future<void> _dropStale(Directory dir, String prefix, String keep) async {
    try {
      await for (final e in dir.list()) {
        final name = p.basename(e.path);
        if (e is File && name.startsWith(prefix) && name != keep) await e.delete();
      }
    } catch (_) {}
  }

  Future<File?> _render(String pdfPath, int pageNumber, double width, File out) async {
    final doc = await PdfDocument.openFile(pdfPath);
    try {
      if (doc.pages.isEmpty) return null;
      final page = doc.pages[(pageNumber - 1).clamp(0, doc.pages.length - 1)];
      final size = renderSize(page.width, page.height, width);
      if (size == null) return null;
      final (w, h) = size;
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

  /// Fits the entire page within the cover raster budget, including extremely
  /// narrow receipts. Compute ratios before multiplying to avoid overflow.
  static (int, int)? renderSize(double pageWidth, double pageHeight, double width) {
    if (!pageWidth.isFinite || !pageHeight.isFinite || !width.isFinite ||
        pageWidth <= 0 || pageHeight <= 0 || width <= 0) {
      return null;
    }
    final w = width.clamp(1, 1024).round();
    final aspect = pageWidth / pageHeight;
    if (aspect < w / 1536) return (math.max(1, (1536 * aspect).round()), 1536);
    return (w, math.max(1, (w / aspect).round()));
  }
}
