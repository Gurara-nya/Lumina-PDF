import 'dart:ui' show Rect;

import '../models/annotation.dart';
import '../models/document_session.dart';
import 'page_text_index.dart';

class MarkdownExportOptions {
  const MarkdownExportOptions({
    this.includeContext = true,
    this.includeForeign = true,
    this.includeBookmarks = true,
  });

  /// Adds the full sentence around each quote.
  final bool includeContext;

  /// Includes annotations made by other PDF apps.
  final bool includeForeign;
  final bool includeBookmarks;
}

/// Turns annotations into a Markdown study digest that people and AI agents
/// can read: page numbers, the exact quoted text, the sentence it sits in,
/// and the comment.
abstract final class MarkdownExporter {
  static Future<String> build({
    required String title,
    required String fileName,
    required int pageCount,
    required List<PdfAnnotation> annotations,
    List<ForeignAnnotation> foreign = const [],
    List<DocumentBookmark> bookmarks = const [],
    required Future<PageTextIndex?> Function(int page) textOf,
    MarkdownExportOptions options = const MarkdownExportOptions(),
    DateTime? now,
  }) async {
    final time = now ?? DateTime.now();
    final sorted = [...annotations]..sort(_byPosition);
    final foreignShown = options.includeForeign ? ([...foreign]..sort((a, b) {
        final p = a.pageNumber.compareTo(b.pageNumber);
        return p != 0 ? p : a.bounds.top.compareTo(b.bounds.top);
      })) : const <ForeignAnnotation>[];
    final pages = <int>{...sorted.map((a) => a.pageNumber), ...foreignShown.map((a) => a.pageNumber)}.toList()..sort();

    final b = StringBuffer()
      ..writeln('---')
      ..writeln('title: ${_yaml(title)}')
      ..writeln('source: ${_yaml(fileName)}')
      ..writeln('pages: $pageCount')
      ..writeln('annotations: ${sorted.length + foreignShown.length}')
      ..writeln('bookmarks: ${bookmarks.length}')
      ..writeln('exported: ${_iso(time)}')
      ..writeln('generator: "Lumina PDF"')
      ..writeln('---')
      ..writeln()
      ..writeln('<!-- 每条批注包含：页码、批注类型、引用原文（被标注的文字）、原句上下文、批注内容。 -->')
      ..writeln()
      ..writeln('# ${_inline(title)} · 批注笔记')
      ..writeln()
      ..writeln('> 共 ${sorted.length + foreignShown.length} 条批注，分布在 ${pages.length} 页 · 导出于 ${_human(time)}')
      ..writeln();

    if (pages.isEmpty) {
      b.writeln('_当前文档暂无批注。_');
    } else {
      b.writeln('**目录**：${pages.map((p) => '[第 $p 页](#p$p)').join(' · ')}');
      b.writeln();
    }

    var n = 0;
    for (final page in pages) {
      final idx = await textOf(page);
      b
        ..writeln('## 第 $page 页 <a id="p$page"></a>')
        ..writeln();
      for (final a in sorted.where((a) => a.pageNumber == page)) {
        n++;
        _writeAnnotation(b, n, a, idx, options);
      }
      final others = foreignShown.where((a) => a.pageNumber == page).toList();
      for (final f in others) {
        n++;
        _writeForeign(b, n, f, idx, options);
      }
    }

    if (options.includeBookmarks && bookmarks.isNotEmpty) {
      b
        ..writeln('## 书签')
        ..writeln();
      for (final bm in [...bookmarks]..sort((a, b) => a.pageNumber.compareTo(b.pageNumber))) {
        b.writeln('- [第 ${bm.pageNumber} 页](#p${bm.pageNumber})：${_inline(bm.title)}');
      }
      b.writeln();
    }
    return b.toString();
  }

  static int _byPosition(PdfAnnotation a, PdfAnnotation b) {
    final p = a.pageNumber.compareTo(b.pageNumber);
    if (p != 0) return p;
    final y = a.bounds.top.compareTo(b.bounds.top);
    return y != 0 ? y : a.bounds.left.compareTo(b.bounds.left);
  }

  static String _emoji(PdfAnnotation a) => switch (a) {
    TextMarkupAnnotation(:final markupKind) => switch (markupKind) {
      TextMarkupKind.highlight => '🖍️',
      TextMarkupKind.underline => '➖',
      TextMarkupKind.strikethrough => '❌',
    },
    InkAnnotation(:final isHighlighter) => isHighlighter ? '🖌️' : '✏️',
    ShapeAnnotation(:final shapeKind) => switch (shapeKind) {
      AnnotationShapeKind.arrow => '➡️',
      AnnotationShapeKind.line => '📏',
      AnnotationShapeKind.ellipse => '⭕',
      _ => '🔲',
    },
    StickyNoteAnnotation() => '💬',
    TextBoxAnnotation() => '🔤',
  };

  static void _writeAnnotation(StringBuffer b, int n, PdfAnnotation a, PageTextIndex? idx, MarkdownExportOptions o) {
    final ctx = idx?.contextFor(a) ?? (quote: '', sentence: '');
    final colour = '${AnnotationColors.emojiOf(a.color)} ${AnnotationColors.nameOf(a.color)}';
    b.writeln('### $n. ${_emoji(a)} ${a.typeLabel}');
    switch (a) {
      case TextMarkupAnnotation():
        final quote = a.quotedText.trim().isNotEmpty ? a.quotedText.trim() : ctx.quote;
        if (quote.isNotEmpty) {
          final q = _inline(quote);
          final styled = switch (a.markupKind) {
            TextMarkupKind.highlight => '==$q==',
            TextMarkupKind.underline => '<u>$q</u>',
            TextMarkupKind.strikethrough => '~~$q~~',
          };
          b.writeln('> $styled');
          b.writeln();
        }
        if (o.includeContext && ctx.sentence.isNotEmpty && ctx.sentence != quote) {
          b.writeln('- **原句**：${_inline(ctx.sentence)}');
        }
        if (a.comment.trim().isNotEmpty) b.writeln('- **批注**：${_multiline(a.comment)}');
      case StickyNoteAnnotation():
        if (a.quotedText.trim().isNotEmpty) {
          b.writeln('> ${_inline(a.quotedText.trim())}');
          b.writeln();
        }
        if (a.title.trim().isNotEmpty) b.writeln('- **标题**：${_inline(a.title.trim())}');
        b.writeln('- **批注**：${_multiline(a.content)}');
        if (o.includeContext && ctx.sentence.isNotEmpty) b.writeln('- **附近原文**：${_inline(ctx.sentence)}');
      case TextBoxAnnotation():
        b.writeln('- **页面文字**：${_multiline(a.text)}');
        if (o.includeContext && ctx.sentence.isNotEmpty) b.writeln('- **附近原文**：${_inline(ctx.sentence)}');
      case InkAnnotation() || ShapeAnnotation():
        if (ctx.quote.isNotEmpty) {
          b.writeln('- **圈注原文**：${_inline(ctx.quote)}');
        } else if (o.includeContext && ctx.sentence.isNotEmpty) {
          b.writeln('- **附近原文**：${_inline(ctx.sentence)}');
        } else {
          b.writeln('- _手绘标注（无对应文字），请查看 PDF 第 ${a.pageNumber} 页_');
        }
        if (a.comment.trim().isNotEmpty) b.writeln('- **批注**：${_multiline(a.comment)}');
    }
    final meta = [colour, if (a.author.isNotEmpty) a.author, _human(a.updatedAt)];
    b
      ..writeln('- <sub>${meta.join(' · ')}</sub>')
      ..writeln();
  }

  static void _writeForeign(StringBuffer b, int n, ForeignAnnotation f, PageTextIndex? idx, MarkdownExportOptions o) {
    b.writeln('### $n. 📎 ${f.typeLabel}（其他软件）');
    var quote = '';
    if (idx != null) {
      if (f.isTextMarkup && f.quads.isNotEmpty) {
        quote = idx.textIn(f.quads);
      } else if (f.bounds != Rect.zero && f.subtype != 'Text') {
        quote = idx.textInRegion(f.bounds.inflate(0.003));
      }
    }
    if (quote.isNotEmpty) {
      b
        ..writeln('> ${_inline(quote)}')
        ..writeln();
    }
    if (f.contents.trim().isNotEmpty) b.writeln('- **批注**：${_multiline(f.contents)}');
    if (o.includeContext && idx != null && f.subtype == 'Text') {
      final s = idx.sentenceNear(f.bounds.center);
      if (s.isNotEmpty) b.writeln('- **附近原文**：${_inline(s)}');
    }
    final meta = [if (f.author.isNotEmpty) f.author, if ((f.modified ?? '').isNotEmpty) _pdfDateHuman(f.modified!)];
    if (meta.isNotEmpty) b.writeln('- <sub>${meta.join(' · ')}</sub>');
    b.writeln();
  }

  static String _yaml(String s) => '"${s.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';

  static String _inline(String s) => s
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .replaceAll('\\', '\\\\')
      .replaceAll('*', '\\*')
      .replaceAll('_', '\\_')
      .replaceAll('`', '\\`')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .trim();

  static String _multiline(String s) {
    final lines = s.trim().split(RegExp(r'\r?\n'));
    if (lines.length == 1) return _inline(lines.first);
    return lines.map(_inline).join('<br>');
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  static String _human(DateTime t) {
    final l = t.toLocal();
    return '${l.year}-${_two(l.month)}-${_two(l.day)} ${_two(l.hour)}:${_two(l.minute)}';
  }

  static String _iso(DateTime t) {
    final l = t.toLocal();
    final off = l.timeZoneOffset;
    final sign = off.isNegative ? '-' : '+';
    return '${l.year}-${_two(l.month)}-${_two(l.day)}T${_two(l.hour)}:${_two(l.minute)}:${_two(l.second)}'
        '$sign${_two(off.inHours.abs())}:${_two(off.inMinutes.abs() % 60)}';
  }

  static String _pdfDateHuman(String d) {
    final m = RegExp(r'D:(\d{4})(\d{2})?(\d{2})?(\d{2})?(\d{2})?').firstMatch(d);
    if (m == null) return d;
    return '${m.group(1)}-${m.group(2) ?? '01'}-${m.group(3) ?? '01'} ${m.group(4) ?? '00'}:${m.group(5) ?? '00'}';
  }
}
