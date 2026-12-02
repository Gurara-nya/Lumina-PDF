import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart' hide PdfAnnotation;

import '../models/annotation.dart';
import '../models/document_session.dart';
import 'markdown_export.dart';
import 'page_text_index.dart';

/// Builds a Markdown digest for a document that is not open in a reader.
Future<String> buildMarkdownForFile({
  required String path,
  required String title,
  required DocumentAnnotationBundle bundle,
  List<ForeignAnnotation> foreign = const [],
  bool includeContext = true,
}) async {
  PdfDocument? doc;
  DocumentTextCache? cache;
  try {
    doc = await PdfDocument.openFile(path);
    cache = DocumentTextCache(doc);
  } catch (_) {}
  try {
    return await MarkdownExporter.build(
      title: p.basenameWithoutExtension(title),
      fileName: p.basename(path),
      pageCount: doc?.pages.length ?? 0,
      annotations: bundle.annotations,
      foreign: foreign,
      bookmarks: bundle.bookmarks,
      textOf: (page) => cache?.page(page) ?? Future.value(null),
      options: MarkdownExportOptions(includeContext: includeContext),
    );
  } finally {
    await doc?.dispose();
  }
}
