import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:pdf/pdf.dart' show PdfPageFormat;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart' as pdfrx;

import '../models/annotation.dart';
import '../painting/annotation_painter.dart';

/// Flattened ("image") export: every page rendered with its annotations
/// burnt in. Used for encrypted PDFs that cannot take real annotations, and
/// for printing where pixel-identical output matters.
class PdfExportService {
  Future<Uint8List> exportFlattened({
    required String sourcePath,
    required String documentTitle,
    required List<PdfAnnotation> annotations,
    void Function(int current, int total)? onProgress,
  }) async {
    final source = await pdfrx.PdfDocument.openFile(sourcePath);
    try {
      final out = pw.Document(title: '$documentTitle（批注图片版）', creator: 'Lumina PDF');
      final byPage = <int, List<PdfAnnotation>>{};
      for (final a in annotations) {
        byPage.putIfAbsent(a.pageNumber, () => []).add(a);
      }
      final total = source.pages.length;
      for (var i = 0; i < total; i++) {
        final page = source.pages[i];
        onProgress?.call(i + 1, total);
        final longest = page.width > page.height ? page.width : page.height;
        final scale = longest * 2 > 2200 ? 2200 / longest : 2.0;
        final w = (page.width * scale).round().clamp(1, 2600);
        final h = (page.height * scale).round().clamp(1, 2600);
        final image = await page.renderForDisplay(
          fullWidth: w.toDouble(),
          fullHeight: h.toDouble(),
          width: w,
          height: h,
          backgroundColor: 0xFFFFFFFF,
        );
        if (image == null) continue;
        Uint8List png;
        try {
          final recorder = ui.PictureRecorder();
          final canvas = ui.Canvas(recorder);
          final rect = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
          canvas.drawRect(rect, Paint()..color = Colors.white);
          canvas.drawImageRect(
            image,
            Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
            rect,
            Paint()..filterQuality = FilterQuality.high,
          );
          final anns = byPage[page.pageNumber];
          if (anns != null) paintPageAnnotations(canvas, rect, anns, includeWidgets: true);
          final picture = recorder.endRecording();
          final composed = await picture.toImage(w, h);
          try {
            png = (await composed.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
          } finally {
            composed.dispose();
            picture.dispose();
          }
        } finally {
          image.dispose();
        }
        final mem = pw.MemoryImage(png);
        out.addPage(
          pw.Page(
            pageFormat: PdfPageFormat(page.width, page.height),
            margin: pw.EdgeInsets.zero,
            build: (_) => pw.FullPage(ignoreMargins: true, child: pw.Image(mem, fit: pw.BoxFit.fill)),
          ),
        );
      }
      return await out.save();
    } finally {
      await source.dispose();
    }
  }
}
