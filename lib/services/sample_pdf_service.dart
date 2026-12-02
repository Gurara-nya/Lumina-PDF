import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Generates the built-in hands-on guide on first launch.
class SamplePdfService {
  static const String sampleFileName = 'Lumina_PDF_Guide_v2.pdf';
  static const String displayTitle = 'Lumina PDF 上手指南.pdf';
  static const int pageCount = 5;

  Future<File> ensureSamplePdf({bool forceRegenerate = false}) async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'LuminaPDF'));
    if (!await dir.exists()) await dir.create(recursive: true);
    final file = File(p.join(dir.path, sampleFileName));
    if (await file.exists() && !forceRegenerate && await file.length() > 1024) return file;
    await file.writeAsBytes(await buildGuide(), flush: true);
    return file;
  }

  static Future<List<int>> buildGuide() async {
    final doc = pw.Document(
      title: 'Lumina PDF - Hands-on Guide',
      author: 'Lumina PDF',
      subject: 'Reading, annotating and sharing PDFs',
    );
    const accent = PdfColor.fromInt(0xFF007AFF);
    const ink = PdfColor.fromInt(0xFF1C1C1E);
    const muted = PdfColor.fromInt(0xFF6B6B70);
    const card = PdfColor.fromInt(0xFFF2F2F7);
    const line = PdfColor.fromInt(0xFFE3E3E8);

    pw.Widget header(String chapter, int n) => pw.Container(
      margin: const pw.EdgeInsets.only(bottom: 22),
      padding: const pw.EdgeInsets.only(bottom: 8),
      decoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: line))),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text('LUMINA PDF  /  $chapter', style: pw.TextStyle(fontSize: 9, color: accent, fontWeight: pw.FontWeight.bold, letterSpacing: 1)),
          pw.Text('$n / $pageCount', style: const pw.TextStyle(fontSize: 9, color: muted)),
        ],
      ),
    );

    pw.Widget tile(String title, String body) => pw.Container(
      padding: const pw.EdgeInsets.all(14),
      decoration: const pw.BoxDecoration(color: card, borderRadius: pw.BorderRadius.all(pw.Radius.circular(14))),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(title, style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold, color: ink)),
          pw.SizedBox(height: 6),
          pw.Text(body, style: const pw.TextStyle(fontSize: 10.5, color: muted, lineSpacing: 3)),
        ],
      ),
    );

    pw.Widget para(String text, {double size = 11.5}) => pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 10),
      child: pw.Text(text, style: pw.TextStyle(fontSize: size, color: ink, lineSpacing: 4.5)),
    );

    pw.Page page(List<pw.Widget> children) => pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(48, 44, 48, 44),
      build: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: children),
    );

    doc.addPage(page([
      pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: const pw.BoxDecoration(color: accent, borderRadius: pw.BorderRadius.all(pw.Radius.circular(20))),
        child: pw.Text('HANDS-ON GUIDE', style: pw.TextStyle(color: PdfColors.white, fontSize: 8.5, fontWeight: pw.FontWeight.bold, letterSpacing: 1.2)),
      ),
      pw.SizedBox(height: 24),
      pw.Text('Lumina PDF', style: pw.TextStyle(fontSize: 40, fontWeight: pw.FontWeight.bold, color: ink)),
      pw.SizedBox(height: 6),
      pw.Text('Read, annotate and share PDFs that anyone - and any AI - can understand.', style: pw.TextStyle(fontSize: 15, color: accent, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 20),
      para('Every sentence in this guide is real, selectable text. Try each tool on the pages that follow: highlight a sentence, scribble a note in the margin, draw an arrow, then export your notes as Markdown or save them straight into this PDF.'),
      pw.SizedBox(height: 14),
      pw.Row(children: [
        pw.Expanded(child: tile('Annotations live in the PDF', 'Highlights, ink, shapes, notes and text boxes are written as standard PDF annotations. Acrobat, Edge, Chrome, WPS and phone readers all show them.')),
        pw.SizedBox(width: 12),
        pw.Expanded(child: tile('Readable by AI agents', 'Each annotation stores the quoted text and your comment. An optional index page lists everything as plain text for any agent to read.')),
      ]),
      pw.SizedBox(height: 12),
      pw.Row(children: [
        pw.Expanded(child: tile('One-tap Markdown', 'Export or copy all annotations as Markdown with page numbers, the exact quote and the full original sentence.')),
        pw.SizedBox(width: 12),
        pw.Expanded(child: tile('Liquid glass interface', 'Floating glass controls bend the page behind them, and every movement runs on interruptible springs.')),
      ]),
      pw.Spacer(),
      pw.Container(
        padding: const pw.EdgeInsets.all(14),
        decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFEAF2FF), borderRadius: pw.BorderRadius.all(pw.Radius.circular(12))),
        child: pw.Text('Quick try: choose the Highlight tool and drag across this sentence - the highlight snaps to the text.', style: pw.TextStyle(fontSize: 10.5, color: accent, fontWeight: pw.FontWeight.bold)),
      ),
    ]));

    doc.addPage(page([
      header('HIGHLIGHTING', 2),
      pw.Text('1. Text that snaps to your highlighter', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold, color: ink)),
      pw.SizedBox(height: 12),
      para('Reading is a conversation with the author. Good notes capture what matters and why it matters to you. The best highlight is short: a single claim, a definition, or a number you want to remember.'),
      para('With the Highlight, Underline or Strikethrough tool selected, drag across any words on this page. Lumina follows the lines of text, so a multi-line selection becomes a clean set of highlights rather than a rough rectangle.'),
      para('In Browse mode, select text the usual way and pick a colour from the floating glass menu. Tap an existing highlight to change its colour, add a comment, copy the quote, or delete it.'),
      pw.SizedBox(height: 8),
      pw.Container(
        padding: const pw.EdgeInsets.all(16),
        decoration: const pw.BoxDecoration(color: card, borderRadius: pw.BorderRadius.all(pw.Radius.circular(14))),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text('Practice paragraph', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold, color: accent)),
          pw.SizedBox(height: 8),
          pw.Text(
            'The mitochondrion is often called the powerhouse of the cell. It converts nutrients into adenosine triphosphate, the molecule that stores energy for almost every cellular process. Cells that need a lot of energy, such as muscle cells, contain thousands of mitochondria.',
            style: const pw.TextStyle(fontSize: 11.5, color: ink, lineSpacing: 5),
          ),
        ]),
      ),
      pw.SizedBox(height: 16),
      para('When you export to Markdown, each highlight is listed with its page number, the exact words you marked, and the complete sentence around them - perfect context for a study digest or an AI assistant.', size: 11),
    ]));

    doc.addPage(page([
      header('DRAWING', 3),
      pw.Text('2. Ink, shapes, notes and text boxes', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold, color: ink)),
      pw.SizedBox(height: 10),
      para('Pens respond to stylus pressure, markers blend like real highlighters, and two fingers always zoom - even while drawing. Use the space below as a sketch pad.', size: 11),
      pw.SizedBox(height: 10),
      pw.Expanded(
        child: pw.Container(
          width: double.infinity,
          padding: const pw.EdgeInsets.all(16),
          decoration: pw.BoxDecoration(border: pw.Border.all(color: line, width: 1.5), borderRadius: const pw.BorderRadius.all(pw.Radius.circular(14))),
          child: pw.Column(children: [
            pw.Text('SKETCH AREA', style: pw.TextStyle(fontSize: 9, color: muted, fontWeight: pw.FontWeight.bold, letterSpacing: 1.2)),
            pw.Spacer(),
            pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
              pw.Container(
                width: 140,
                height: 54,
                alignment: pw.Alignment.center,
                decoration: pw.BoxDecoration(color: card, border: pw.Border.all(color: accent), borderRadius: const pw.BorderRadius.all(pw.Radius.circular(10))),
                child: pw.Text('Draft', style: pw.TextStyle(fontSize: 11, color: accent, fontWeight: pw.FontWeight.bold)),
              ),
              pw.Text('connect with the arrow tool', style: const pw.TextStyle(fontSize: 9, color: muted)),
              pw.Container(
                width: 140,
                height: 54,
                alignment: pw.Alignment.center,
                decoration: pw.BoxDecoration(color: card, border: pw.Border.all(color: accent), borderRadius: const pw.BorderRadius.all(pw.Radius.circular(10))),
                child: pw.Text('Published', style: pw.TextStyle(fontSize: 11, color: accent, fontWeight: pw.FontWeight.bold)),
              ),
            ]),
            pw.Spacer(),
          ]),
        ),
      ),
    ]));

    doc.addPage(page([
      header('SHORTCUTS', 4),
      pw.Text('3. Keyboard and gestures', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold, color: ink)),
      pw.SizedBox(height: 14),
      pw.TableHelper.fromTextArray(
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: PdfColors.white, fontSize: 10),
        headerDecoration: const pw.BoxDecoration(color: accent),
        cellStyle: const pw.TextStyle(fontSize: 10, color: ink),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        border: pw.TableBorder.all(color: line),
        oddRowDecoration: const pw.BoxDecoration(color: card),
        headers: const ['Shortcut', 'Action'],
        data: const [
          ['V / H / P / M / R / N / T / E', 'Browse, highlight, pen, marker, shape, note, text, eraser'],
          ['Ctrl + S', 'Write annotations into the PDF'],
          ['Ctrl + Shift + M', 'Copy all annotations as Markdown'],
          ['Ctrl + F', 'Search the document'],
          ['Ctrl + Z / Ctrl + Y', 'Undo / redo'],
          ['Ctrl + B', 'Bookmark this page'],
          ['Ctrl + + / Ctrl + - / Ctrl + 0', 'Zoom in / out / reset'],
          ['Delete', 'Delete the selected annotation'],
          ['Ctrl + Tab, Ctrl + W', 'Next document, close document'],
          ['Two fingers', 'Zoom and pan, even while drawing'],
        ],
      ),
    ]));

    doc.addPage(page([
      header('SHARING', 5),
      pw.Text('4. Share with people and AI agents', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold, color: ink)),
      pw.SizedBox(height: 12),
      para('Lumina writes your annotations into the PDF as an incremental update. The original bytes stay untouched, so you can always remove Lumina\'s changes in one step.'),
      para('Send the file to a colleague and they will see every highlight and note in their own reader. Send it to an AI agent and it can read the annotation type, the quoted text and your comment from each annotation.'),
      tile('Export for AI', 'Adds annotation index pages at the end of the exported copy: page number, quote, sentence and comment as plain text that any agent can extract.'),
      pw.SizedBox(height: 12),
      tile('Markdown digest', 'Copy or save a Markdown file with front matter, a table of contents, quotes styled by markup type, full-sentence context and bookmarks.'),
      pw.Spacer(),
      pw.Divider(color: line),
      pw.Text('Happy reading - Lumina PDF', style: pw.TextStyle(fontSize: 10, color: accent, fontWeight: pw.FontWeight.bold)),
    ]));

    return doc.save();
  }
}
