import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:pdfrx/pdfrx.dart' hide PdfAnnotation;

import '../models/annotation.dart';

/// Character geometry of one page in normalised display coordinates.
///
/// Powers text-snapped highlighting (drag across text and the highlight
/// follows the lines), quotes for every kind of annotation, and the full
/// "original sentence" context in Markdown exports.
class PageTextIndex {
  PageTextIndex._(this.pageNumber, this.text, this.rects);

  final int pageNumber;
  final String text;

  /// One rect per character of [text]; [Rect.zero] for synthetic characters.
  final List<Rect> rects;

  bool get isEmpty => text.trim().isEmpty;

  static Rect _normalized(PdfRect bounds, PdfPage page) {
    if (bounds.isEmpty) return Rect.zero;
    final r = bounds.toRect(page: page);
    return Rect.fromLTRB(r.left / page.width, r.top / page.height, r.right / page.width, r.bottom / page.height);
  }

  static Future<PageTextIndex?> load(PdfPage page) async {
    try {
      final t = await page.loadStructuredText();
      if (page.width <= 0 || page.height <= 0) return null;
      return PageTextIndex._(page.pageNumber, t.fullText, [
        for (var i = 0; i < t.fullText.length; i++)
          i < t.charRects.length ? _normalized(t.charRects[i], page) : Rect.zero,
      ]);
    } catch (_) {
      return null;
    }
  }

  /// The viewer already owns the glyphs. Join an ordinary word space into
  /// the same line of markup without fetching or indexing the whole page again.
  static List<NormRect> selectionLines(PdfPage page, PdfPageTextRange range) {
    final text = range.pageText;
    final end = math.min(range.end, math.min(text.fullText.length, text.charRects.length));
    if (range.start < 0 || range.start >= end || page.width <= 0 || page.height <= 0) return [];
    final run = PageTextIndex._(page.pageNumber, text.fullText.substring(range.start, end), [
      for (var i = range.start; i < end; i++) _normalized(text.charRects[i], page),
    ]);
    return run.lineRects(0, run.rects.length - 1, pageAspect: page.width / page.height);
  }

  bool _isVisible(int i) => rects[i] != Rect.zero && text.codeUnitAt(i) > 0x20;

  /// Index of the character nearest to [p] (vertical distance weighs more,
  /// so a drag tracks the line under the finger).
  int? nearestChar(Offset p, {double maxDistance = 0.08}) {
    var best = -1;
    var bestD = double.infinity;
    for (var i = 0; i < rects.length; i++) {
      if (!_isVisible(i)) continue;
      final r = rects[i];
      final dx = p.dx < r.left ? r.left - p.dx : (p.dx > r.right ? p.dx - r.right : 0.0);
      final dy = p.dy < r.top ? r.top - p.dy : (p.dy > r.bottom ? p.dy - r.bottom : 0.0);
      final d = dx * dx + dy * dy * 9;
      if (d < bestD) {
        bestD = d;
        best = i;
        if (d == 0) break;
      }
    }
    if (best < 0 || math.sqrt(bestD) > maxDistance) return null;
    return best;
  }

  /// Line rectangles covering characters [start, end] (inclusive).
  List<NormRect> lineRects(int start, int end, {double? pageAspect}) {
    final a = math.min(start, end), b = math.max(start, end);
    final lines = <Rect>[];
    Rect? cur;
    double? lastLeft;
    for (var i = a; i <= b && i < rects.length; i++) {
      if (!_isVisible(i)) continue;
      final r = rects[i];
      if (cur == null) {
        cur = r;
      } else {
        final band = cur.height * 0.5;
        final sameLine = (r.center.dy - cur.center.dy).abs() < band && (lastLeft == null || r.left >= lastLeft - cur.height);
        final gap = math.max(r.left - cur.right, cur.left - r.right);
        final adjacent = pageAspect == null || gap * pageAspect <= math.max(r.height, cur.height) * 1.2;
        if (sameLine && adjacent) {
          cur = cur.expandToInclude(r);
        } else {
          lines.add(cur);
          cur = r;
        }
      }
      lastLeft = r.left;
    }
    if (cur != null) lines.add(cur);
    return [
      for (final l in lines)
        NormRect.fromNormRect(Rect.fromLTRB(l.left, l.top - l.height * 0.06, l.right, l.bottom + l.height * 0.06)),
    ];
  }

  String textOf(int start, int end) {
    final a = math.min(start, end), b = math.max(start, end);
    if (a < 0 || b >= text.length) return '';
    return _clean(text.substring(a, b + 1));
  }

  /// Characters whose centres fall inside any of [areas].
  (int, int)? rangeIn(List<Rect> areas, {double inflate = 0.002}) {
    var lo = -1, hi = -1;
    final inflated = areas.map((r) => r.inflate(inflate)).toList();
    for (var i = 0; i < rects.length; i++) {
      if (!_isVisible(i)) continue;
      final c = rects[i].center;
      if (inflated.any((r) => r.contains(c))) {
        if (lo < 0) lo = i;
        hi = i;
      }
    }
    return lo < 0 ? null : (lo, hi);
  }

  /// Text covered by a set of rectangles (e.g. a highlight).
  String textIn(List<Rect> areas) {
    final r = rangeIn(areas);
    if (r == null) return '';
    final buf = StringBuffer();
    final inflated = areas.map((x) => x.inflate(0.002)).toList();
    for (var i = r.$1; i <= r.$2; i++) {
      final ch = text[i];
      if (_isVisible(i)) {
        if (inflated.any((x) => x.contains(rects[i].center))) buf.write(ch);
      } else {
        buf.write(ch == '\n' || ch == '\r' ? ' ' : ch);
      }
    }
    return _clean(buf.toString());
  }

  /// The sentence(s) containing [start, end], trimmed to a readable length.
  String sentenceAround(int start, int end, {int maxLength = 320}) {
    if (text.isEmpty) return '';
    var a = math.max(0, math.min(start, end));
    var b = math.min(text.length - 1, math.max(start, end));
    bool isTerminator(int i) {
      final c = text[i];
      if ('。！？!?；;…'.contains(c)) return true;
      if (c == '.') return i + 1 >= text.length || text[i + 1] == ' ' || text[i + 1] == '\n';
      return false;
    }

    while (a > 0 && !isTerminator(a - 1) && b - a < maxLength) {
      a--;
    }
    while (b < text.length - 1 && !isTerminator(b) && b - a < maxLength) {
      b++;
    }
    var s = _clean(text.substring(a, b + 1));
    if (s.length > maxLength) s = '${s.substring(0, maxLength)}…';
    return s;
  }

  /// Nearest sentence to a point (sticky notes, text boxes).
  String sentenceNear(Offset p) {
    final i = nearestChar(p, maxDistance: 0.12);
    if (i == null) return '';
    return sentenceAround(i, i);
  }

  /// Text inside a region (ink scribbles, shapes drawn around text).
  String textInRegion(Rect region, {int maxLength = 320}) {
    final s = textIn([region]);
    return s.length > maxLength ? '${s.substring(0, maxLength)}…' : s;
  }

  static String _clean(String s) =>
      s.replaceAll(RegExp(r'[\r\n]+'), ' ').replaceAll(RegExp(r'\s{2,}'), ' ').replaceAll('\u0000', '').trim();

  /// Best "original text" for an annotation: the exact covered text plus the
  /// full sentence around it.
  ({String quote, String sentence}) contextFor(PdfAnnotation a) {
    switch (a) {
      case TextMarkupAnnotation():
        final areas = a.rects.map((r) => r.asRect).toList();
        final range = rangeIn(areas);
        final quote = a.quotedText.trim().isNotEmpty ? a.quotedText.trim() : textIn(areas);
        final sentence = range == null ? '' : sentenceAround(range.$1, range.$2);
        return (quote: quote, sentence: sentence);
      case StickyNoteAnnotation():
        final s = sentenceNear(Offset(a.position.x, a.position.y));
        return (quote: a.quotedText.trim(), sentence: s);
      case TextBoxAnnotation():
        return (quote: '', sentence: sentenceNear(Offset(a.position.x, a.position.y)));
      case InkAnnotation() || ShapeAnnotation():
        final region = a.bounds.inflate(0.004);
        final inside = textInRegion(region);
        if (inside.isNotEmpty) return (quote: inside, sentence: '');
        return (quote: '', sentence: sentenceNear(region.center));
    }
  }
}

/// Lazily loads [PageTextIndex]es for a document.
class DocumentTextCache {
  DocumentTextCache(this.document, {this.maxPages = 24}) : assert(maxPages > 0);

  final PdfDocument document;
  final int maxPages;
  final Map<int, Future<PageTextIndex?>> _pending = {};
  final Map<int, PageTextIndex> _ready = {};

  Future<PageTextIndex?> page(int pageNumber) {
    if (pageNumber < 1 || pageNumber > document.pages.length) return Future.value(null);
    final hit = ready(pageNumber);
    if (hit != null) return Future.value(hit);
    return _pending.putIfAbsent(pageNumber, () => _load(pageNumber));
  }

  /// Synchronous access when the page has already been loaded.
  PageTextIndex? ready(int pageNumber) {
    final hit = _ready.remove(pageNumber);
    if (hit != null) _ready[pageNumber] = hit;
    return hit;
  }

  Future<PageTextIndex?> _load(int pageNumber) async {
    try {
      final index = await PageTextIndex.load(document.pages[pageNumber - 1]);
      if (index != null) {
        _ready[pageNumber] = index;
        if (_ready.length > maxPages) _ready.remove(_ready.keys.first);
      }
      return index;
    } finally {
      _pending.remove(pageNumber);
    }
  }

  Future<PageTextIndex?> warm(int pageNumber) => page(pageNumber);
}
