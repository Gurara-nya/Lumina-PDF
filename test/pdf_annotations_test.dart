import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/pdf/pdf_annotations.dart';
import 'package:lumina_pdf/pdf/pdf_core.dart';
import 'package:pdf/pdf.dart' as pdf;
import 'package:pdf/widgets.dart' as pw;

Future<Uint8List> _samplePdf({required bool xrefStream, int pages = 3}) async {
  final doc = pw.Document(
    compress: xrefStream,
    version: xrefStream ? pdf.PdfVersion.pdf_1_5 : pdf.PdfVersion.pdf_1_4,
  );
  for (var i = 0; i < pages; i++) {
    doc.addPage(
      pw.Page(
        pageFormat: pdf.PdfPageFormat.a4,
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text('Page ${i + 1}', style: const pw.TextStyle(fontSize: 24)),
            pw.Text('The quick brown fox jumps over the lazy dog.'),
          ],
        ),
      ),
    );
  }
  return doc.save();
}

List<PdfAnnotation> _annotations() {
  final now = DateTime.utc(2026, 12, 1, 8);
  return [
    TextMarkupAnnotation(
      id: 'hl-1',
      pageNumber: 1,
      colorValue: 0xFFFFD43B,
      opacity: 0.44,
      createdAt: now,
      markupKind: TextMarkupKind.highlight,
      rects: const [NormRect(0.1, 0.1, 0.6, 0.13)],
      quotedText: 'The quick brown fox',
      comment: '关键句',
    ),
    TextMarkupAnnotation(
      id: 'ul-1',
      pageNumber: 1,
      colorValue: 0xFFEF4444,
      opacity: 0.9,
      createdAt: now,
      markupKind: TextMarkupKind.underline,
      rects: const [NormRect(0.1, 0.2, 0.5, 0.23)],
    ),
    InkAnnotation(
      id: 'ink-1',
      pageNumber: 2,
      colorValue: 0xFF2563EB,
      opacity: 1,
      createdAt: now,
      points: const [NormPoint(0.2, 0.3, pressure: 0.4), NormPoint(0.3, 0.35, pressure: 0.9), NormPoint(0.4, 0.3, pressure: 0.6)],
      strokeWidth: 3,
    ),
    ShapeAnnotation(
      id: 'arrow-1',
      pageNumber: 2,
      colorValue: 0xFFEF4444,
      opacity: 0.95,
      createdAt: now,
      shapeKind: AnnotationShapeKind.arrow,
      start: const NormPoint(0.1, 0.6),
      end: const NormPoint(0.5, 0.7),
      strokeWidth: 2.5,
    ),
    ShapeAnnotation(
      id: 'box-1',
      pageNumber: 3,
      colorValue: 0xFF4ADE80,
      opacity: 0.95,
      createdAt: now,
      shapeKind: AnnotationShapeKind.ellipse,
      start: const NormPoint(0.2, 0.2),
      end: const NormPoint(0.4, 0.3),
      strokeWidth: 2.5,
      filled: true,
    ),
    StickyNoteAnnotation(
      id: 'note-1',
      pageNumber: 3,
      colorValue: 0xFFFFD43B,
      opacity: 1,
      createdAt: now,
      position: const NormPoint(0.8, 0.2),
      title: '待确认',
      content: '这里的结论需要和第二章对照。',
    ),
    TextBoxAnnotation(
      id: 'tb-1',
      pageNumber: 3,
      colorValue: 0xFF1E293B,
      opacity: 1,
      createdAt: now,
      position: const NormPoint(0.1, 0.8),
      text: 'Reviewed 已审阅',
    ),
  ];
}

void main() {
  for (final xrefStream in [false, true]) {
    final label = xrefStream ? 'xref stream' : 'xref table';

    test('round-trips Lumina annotations through a PDF ($label)', () async {
      final original = await _samplePdf(xrefStream: xrefStream);
      final anns = _annotations();
      final written = PdfAnnotationIO.write(original, anns, options: const AnnotationWriteOptions(author: 'Tester'));

      // Original bytes are untouched (incremental update).
      expect(written.sublist(0, original.length), original);

      final scan = PdfAnnotationIO.scan(written);
      final (prepared, renderCopy) = PdfAnnotationIO.prepareForViewing(written);
      expect(prepared.hash,scan.hash);
      expect(prepared.pageCount,scan.pageCount);
      expect(renderCopy,PdfAnnotationIO.renderBytes(written));
      expect(PdfAnnotationIO.scan(renderCopy).lumina,isEmpty);
      expect(scan.pageCount, 3);
      expect(scan.lumina.length, anns.length);
      expect(scan.foreign, isEmpty);
      expect(scan.hash, isNotNull);
      expect(scan.luminaBase, original.length);
      final byId = {for (final a in scan.lumina) a.id: a};
      expect((byId['hl-1']! as TextMarkupAnnotation).comment, '关键句');
      expect((byId['note-1']! as StickyNoteAnnotation).content, '这里的结论需要和第二章对照。');
      expect(byId['ink-1']!.pageNumber, 2);

      // Saving again replaces Lumina's previous revision instead of piling up.
      final again = PdfAnnotationIO.write(written, anns.take(3).toList());
      expect(again.length, lessThan(written.length));
      expect(PdfAnnotationIO.scan(again).lumina.length, 3);

      // The renderer copy carries none of Lumina's annotations.
      final render = PdfAnnotationIO.renderBytes(again);
      expect(PdfAnnotationIO.scan(render).lumina, isEmpty);

      // Reverting restores the exact original file.
      expect(PdfAnnotationIO.removeLumina(again), original);

      // With an index page appended.
      final withIndex = PdfAnnotationIO.write(
        original,
        anns,
        options: const AnnotationWriteOptions(appendIndexPages: true, documentTitle: '测试文档'),
      );
      final file = PdfFile.parse(withIndex);
      expect(file.pages().length, greaterThan(3));
      expect(PdfAnnotationIO.scan(withIndex).lumina.length, anns.length);

      final outDir = Directory('build/test_pdf_out')..createSync(recursive: true);
      final tag = xrefStream ? 'stream' : 'table';
      File('${outDir.path}/annotated_$tag.pdf').writeAsBytesSync(written);
      File('${outDir.path}/annotated_index_$tag.pdf').writeAsBytesSync(withIndex);
      File('${outDir.path}/original_$tag.pdf').writeAsBytesSync(original);
    });
  }

  test('maps coordinates for rotated pages consistently', () {
    for (final rotation in [0, 90, 180, 270]) {
      final mapper = PageMapper(
        PdfPageNode(ref: const PdfRef(1), dict: PdfDict(), box: const [10, 20, 610, 820], rotation: rotation),
      );
      for (final p in const [(0.1, 0.2), (0.75, 0.4), (0.5, 0.5)]) {
        final (ux, uy) = mapper.toUser(p.$1, p.$2);
        final (nx, ny) = mapper.toNorm(ux, uy);
        expect(nx, closeTo(p.$1, 1e-9), reason: 'rotation $rotation');
        expect(ny, closeTo(p.$2, 1e-9), reason: 'rotation $rotation');
      }
    }
  });
}
