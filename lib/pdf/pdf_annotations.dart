// Reads and writes Lumina annotations as standard PDF annotations.
//
// Writing appends an incremental update (ISO 32000-1 §7.5.6): the original
// bytes are never touched, every reader (Acrobat, Chrome/Edge, WPS, Preview,
// mobile apps, PDF libraries used by AI agents) sees regular /Highlight,
// /Ink, /Square, /Text … annotations with appearance streams, and Lumina can
// read its own data back losslessly from a private /LuminaData key.
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:crypto/crypto.dart';

import '../models/annotation.dart';
import '../painting/ink_geometry.dart';
import 'pdf_core.dart';

const _kNmPrefix = 'lumina-';

/// Options for writing annotations into a PDF.
class AnnotationWriteOptions {
  const AnnotationWriteOptions({
    this.author = 'Lumina',
    this.appendIndexPages = false,
    this.documentTitle = '',
    this.quoteResolver,
  });

  /// Default author for annotations that carry none.
  final String author;

  /// Appends human- and AI-readable "annotation index" pages at the end.
  final bool appendIndexPages;
  final String documentTitle;

  /// Supplies the page text under an annotation (for /Contents and the index).
  final String Function(PdfAnnotation annotation)? quoteResolver;
}

/// What a PDF already contains.
class EmbeddedAnnotations {
  const EmbeddedAnnotations({
    required this.lumina,
    required this.foreign,
    required this.hash,
    required this.luminaBase,
    required this.encrypted,
    required this.pageCount,
    this.reconstructed = false,
    this.sourceSignature,
  });

  final List<PdfAnnotation> lumina;
  final List<ForeignAnnotation> foreign;

  /// Fingerprint of the Lumina annotations, null when there are none.
  final String? hash;

  /// Byte length of the document before Lumina's trailing updates, if the
  /// newest revisions were all written by Lumina.
  final int? luminaBase;
  final bool encrypted;
  final int pageCount;
  final bool reconstructed;
  final String? sourceSignature;

  EmbeddedAnnotations withSourceSignature(String value) => EmbeddedAnnotations(
    lumina: lumina, foreign: foreign, hash: hash, luminaBase: luminaBase,
    encrypted: encrypted, pageCount: pageCount, reconstructed: reconstructed,
    sourceSignature: value,
  );

  static const empty = EmbeddedAnnotations(
    lumina: [],
    foreign: [],
    hash: null,
    luminaBase: null,
    encrypted: false,
    pageCount: 0,
  );
}

// ---------------------------------------------------------------------------
// Coordinates
// ---------------------------------------------------------------------------

/// Maps between Lumina's normalised display coordinates (top-left origin, as
/// the page is shown, rotation applied) and PDF user space.
class PageMapper {
  PageMapper(this.node);

  final PdfPageNode node;

  int get rotation => node.rotation;
  double get _llx => node.box[0];
  double get _lly => node.box[1];
  double get _w => node.boxWidth;
  double get _h => node.boxHeight;

  /// Width / height of the page as displayed, in points.
  double get displayWidth => rotation % 180 == 0 ? _w : _h;
  double get displayHeight => rotation % 180 == 0 ? _h : _w;

  /// Points per reference unit (Lumina stores widths for a 600 wide page).
  double get refScale => displayWidth / 600.0;

  (double, double) toUser(double nx, double ny) {
    final (u, v) = switch (rotation) {
      90 => (ny, 1 - nx),
      180 => (1 - nx, 1 - ny),
      270 => (1 - ny, nx),
      _ => (nx, ny),
    };
    return (_llx + u * _w, _lly + (1 - v) * _h);
  }

  Offset toUserOffset(Offset n) {
    final (x, y) = toUser(n.dx, n.dy);
    return Offset(x, y);
  }

  (double, double) toNorm(double ux, double uy) {
    final u = (ux - _llx) / _w;
    final v = 1 - (uy - _lly) / _h;
    return switch (rotation) {
      90 => (1 - v, u),
      180 => (1 - u, 1 - v),
      270 => (v, 1 - u),
      _ => (u, v),
    };
  }

  /// Display-space point in points (top-left origin) → user space.
  Offset displayPtToUser(Offset p) => toUserOffset(Offset(p.dx / displayWidth, p.dy / displayHeight));

  /// Normalised rect → axis-aligned user-space rect.
  Rect userRectOf(Rect norm) {
    final a = toUserOffset(norm.topLeft);
    final b = toUserOffset(norm.bottomRight);
    return Rect.fromPoints(a, b);
  }

  Rect normRectOfUser(Rect user) {
    final (x1, y1) = toNorm(user.left, user.top);
    final (x2, y2) = toNorm(user.right, user.bottom);
    return Rect.fromPoints(Offset(x1, y1), Offset(x2, y2));
  }

  /// Form matrix that draws an upright (display-oriented) appearance.
  List<double> get uprightMatrix => switch (rotation) {
    90 => const [0, 1, -1, 0, 0, 0],
    180 => const [-1, 0, 0, -1, 0, 0],
    270 => const [0, -1, 1, 0, 0, 0],
    _ => const [1, 0, 0, 1, 0, 0],
  };
}

// ---------------------------------------------------------------------------
// Content stream builder
// ---------------------------------------------------------------------------

class _Cs {
  final StringBuffer _b = StringBuffer();

  String _n(num v) => formatPdfNumber(v);

  void op(String s) => _b.writeln(s);
  void moveTo(Offset p) => op('${_n(p.dx)} ${_n(p.dy)} m');
  void lineTo(Offset p) => op('${_n(p.dx)} ${_n(p.dy)} l');
  void curveTo(Offset c1, Offset c2, Offset p) =>
      op('${_n(c1.dx)} ${_n(c1.dy)} ${_n(c2.dx)} ${_n(c2.dy)} ${_n(p.dx)} ${_n(p.dy)} c');
  void close() => op('h');
  void fillRgb(int argb) => op('${_rgb(argb)} rg');
  void strokeRgb(int argb) => op('${_rgb(argb)} RG');
  void lineWidth(double w) => op('${_n(w)} w');

  void polygon(List<Offset> pts) {
    if (pts.isEmpty) return;
    moveTo(pts.first);
    for (final p in pts.skip(1)) {
      lineTo(p);
    }
    close();
  }

  /// Rounded rectangle in the current (non-rotated) space.
  void roundRect(Rect r, double radius) {
    final k = 0.5523 * radius;
    final rr = math.min(radius, math.min(r.width, r.height) / 2);
    if (rr <= 0.01) {
      op('${_n(r.left)} ${_n(r.top)} ${_n(r.width)} ${_n(r.height)} re');
      return;
    }
    final kk = k * rr / math.max(radius, 1e-6);
    moveTo(Offset(r.left + rr, r.top));
    lineTo(Offset(r.right - rr, r.top));
    curveTo(Offset(r.right - rr + kk, r.top), Offset(r.right, r.top + rr - kk), Offset(r.right, r.top + rr));
    lineTo(Offset(r.right, r.bottom - rr));
    curveTo(Offset(r.right, r.bottom - rr + kk), Offset(r.right - rr + kk, r.bottom), Offset(r.right - rr, r.bottom));
    lineTo(Offset(r.left + rr, r.bottom));
    curveTo(Offset(r.left + rr - kk, r.bottom), Offset(r.left, r.bottom - rr + kk), Offset(r.left, r.bottom - rr));
    lineTo(Offset(r.left, r.top + rr));
    curveTo(Offset(r.left, r.top + rr - kk), Offset(r.left + rr - kk, r.top), Offset(r.left + rr, r.top));
    close();
  }

  void ellipse(Rect r) {
    const k = 0.5523;
    final cx = r.center.dx, cy = r.center.dy, rx = r.width / 2, ry = r.height / 2;
    moveTo(Offset(cx + rx, cy));
    curveTo(Offset(cx + rx, cy + ry * k), Offset(cx + rx * k, cy + ry), Offset(cx, cy + ry));
    curveTo(Offset(cx - rx * k, cy + ry), Offset(cx - rx, cy + ry * k), Offset(cx - rx, cy));
    curveTo(Offset(cx - rx, cy - ry * k), Offset(cx - rx * k, cy - ry), Offset(cx, cy - ry));
    curveTo(Offset(cx + rx * k, cy - ry), Offset(cx + rx, cy - ry * k), Offset(cx + rx, cy));
    close();
  }

  Uint8List get bytes => Uint8List.fromList(latin1.encode(_b.toString()));
}

String _rgb(int argb) {
  final r = ((argb >> 16) & 0xFF) / 255.0;
  final g = ((argb >> 8) & 0xFF) / 255.0;
  final b = (argb & 0xFF) / 255.0;
  return '${formatPdfNumber(r)} ${formatPdfNumber(g)} ${formatPdfNumber(b)}';
}

PdfArray _colorArray(int argb) => pdfNumbers([
  ((argb >> 16) & 0xFF) / 255.0,
  ((argb >> 8) & 0xFF) / 255.0,
  (argb & 0xFF) / 255.0,
]);

String _pdfDate(DateTime t) {
  final l = t.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  final off = l.timeZoneOffset;
  final sign = off.isNegative ? '-' : '+';
  final oh = two(off.inHours.abs());
  final om = two(off.inMinutes.abs() % 60);
  return "D:${l.year}${two(l.month)}${two(l.day)}${two(l.hour)}${two(l.minute)}${two(l.second)}$sign$oh'$om'";
}

// ---------------------------------------------------------------------------
// CJK text (Adobe-GB1 STSong-Light, UCS-2 encoded, no embedded font)
// ---------------------------------------------------------------------------

abstract final class CjkText {
  static bool isWide(int c) =>
      (c >= 0x1100 && c <= 0x115F) ||
      (c >= 0x2E80 && c <= 0xA4CF) ||
      (c >= 0xAC00 && c <= 0xD7A3) ||
      (c >= 0xF900 && c <= 0xFAFF) ||
      (c >= 0xFE30 && c <= 0xFE4F) ||
      (c >= 0xFF00 && c <= 0xFF60) ||
      (c >= 0xFFE0 && c <= 0xFFE6) ||
      c == 0x2014 || c == 0x2026 || c == 0x201C || c == 0x201D || c == 0x2018 || c == 0x2019;

  static double charWidth(int c) => (c >= 0x20 && c < 0x7F) ? 0.5 : (isWide(c) ? 1.0 : 0.6);

  static double width(String s, double size) {
    var w = 0.0;
    for (final c in s.runes) {
      w += charWidth(c);
    }
    return w * size;
  }

  static String hex(String s) {
    final b = StringBuffer('<');
    for (final c in s.runes) {
      final code = c > 0xFFFF || (c >= 0xD800 && c <= 0xDFFF) ? 0x3F : c;
      b.write(code.toRadixString(16).padLeft(4, '0').toUpperCase());
    }
    b.write('>');
    return b.toString();
  }

  /// Greedy line wrap honouring explicit newlines; breaks Latin text at spaces
  /// where possible and CJK text anywhere.
  static List<String> wrap(String text, double maxWidth, double size) {
    final lines = <String>[];
    for (final para in text.replaceAll('\r', '').split('\n')) {
      if (para.isEmpty) {
        lines.add('');
        continue;
      }
      final runes = para.runes.toList();
      var start = 0;
      while (start < runes.length) {
        var w = 0.0;
        var end = start;
        var lastSpace = -1;
        while (end < runes.length) {
          final cw = charWidth(runes[end]) * size;
          if (w + cw > maxWidth && end > start) break;
          if (runes[end] == 0x20) lastSpace = end;
          w += cw;
          end++;
        }
        if (end < runes.length && lastSpace > start && !isWide(runes[end])) {
          end = lastSpace + 1;
        }
        lines.add(String.fromCharCodes(runes.sublist(start, end)).trimRight());
        start = end;
        while (start < runes.length && runes[start] == 0x20) {
          start++;
        }
      }
    }
    return lines;
  }

  static Uint8List toUnicodeCMap() {
    final b = StringBuffer()
      ..writeln('/CIDInit /ProcSet findresource begin')
      ..writeln('12 dict begin')
      ..writeln('begincmap')
      ..writeln('/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def')
      ..writeln('/CMapName /Lumina-UCS2-Identity def')
      ..writeln('/CMapType 2 def')
      ..writeln('1 begincodespacerange')
      ..writeln('<0000> <FFFF>')
      ..writeln('endcodespacerange');
    final ranges = <String>[];
    for (var hi = 0; hi < 0x100; hi++) {
      if (hi >= 0xD8 && hi <= 0xDF) continue;
      final h = hi.toRadixString(16).padLeft(2, '0').toUpperCase();
      ranges.add('<${h}00> <${h}FF> <${h}00>');
    }
    for (var i = 0; i < ranges.length; i += 100) {
      final chunk = ranges.sublist(i, math.min(i + 100, ranges.length));
      b.writeln('${chunk.length} beginbfrange');
      chunk.forEach(b.writeln);
      b.writeln('endbfrange');
    }
    b
      ..writeln('endcmap')
      ..writeln('CMapName currentdict /CMap defineresource pop')
      ..writeln('end')
      ..writeln('end');
    return Uint8List.fromList(latin1.encode(b.toString()));
  }
}

// ---------------------------------------------------------------------------
// Incremental update builder
// ---------------------------------------------------------------------------

class _Update {
  _Update(this.file, this.baseLength) : _next = file.size;

  final PdfFile file;
  final int baseLength;
  int _next;
  final List<(PdfRef, PdfObj)> _objects = [];
  PdfRef? _fontRef;

  PdfRef alloc() => PdfRef(_next++);

  PdfRef add(PdfObj obj) {
    final ref = alloc();
    _objects.add((ref, obj));
    return ref;
  }

  void put(PdfRef ref, PdfObj obj) => _objects.add((ref, obj));

  bool get isEmpty => _objects.isEmpty;

  /// The shared CJK font, created on first use.
  PdfRef cjkFont() {
    final existing = _fontRef;
    if (existing != null) return existing;
    final descriptor = add(PdfDict({
      'Type': pdfName('FontDescriptor'),
      'FontName': pdfName('STSong-Light'),
      'Flags': const PdfNum(6),
      'FontBBox': pdfNumbers([-25, -254, 1000, 880]),
      'ItalicAngle': const PdfNum(0),
      'Ascent': const PdfNum(880),
      'Descent': const PdfNum(-120),
      'CapHeight': const PdfNum(880),
      'StemV': const PdfNum(93),
    }));
    final cid = add(PdfDict({
      'Type': pdfName('Font'),
      'Subtype': pdfName('CIDFontType0'),
      'BaseFont': pdfName('STSong-Light'),
      'CIDSystemInfo': PdfDict({
        'Registry': PdfStr.ascii('Adobe'),
        'Ordering': PdfStr.ascii('GB1'),
        'Supplement': const PdfNum(4),
      }),
      'FontDescriptor': descriptor,
      'DW': const PdfNum(1000),
      'W': pdfNumbers([1, 95, 500]),
    }));
    final toUnicode = add(PdfStream(PdfDict(), CjkText.toUnicodeCMap()));
    final font = add(PdfDict({
      'Type': pdfName('Font'),
      'Subtype': pdfName('Type0'),
      'BaseFont': pdfName('STSong-Light'),
      'Encoding': pdfName('UniGB-UCS2-H'),
      'DescendantFonts': PdfArray([cid]),
      'ToUnicode': toUnicode,
    }));
    _fontRef = font;
    return font;
  }

  Uint8List build(Map<String, PdfObj> trailerExtras) {
    final out = BytesBuilder(copy: false);
    final repair = file.startXref <= 0;
    out.add(latin1.encode('\n'));
    final offsets = <int, (int, int)>{}; // num -> (offset, gen)
    for (final (ref, obj) in _objects) {
      offsets[ref.num] = (baseLength + out.length, ref.gen);
      out.add(latin1.encode('${ref.num} ${ref.gen} obj\n'));
      writePdfObject(out, obj);
      out.add(latin1.encode('\nendobj\n'));
    }

    final trailer = PdfDict();
    for (final key in ['Root', 'Info', 'ID']) {
      final v = file.trailer[key];
      if (v != null) trailer[key] = v;
    }
    trailer.entries.addAll(trailerExtras);
    if (!repair) trailer['Prev'] = PdfNum(file.startXref);

    final compressed = <int, XrefEntry>{};
    if (repair) {
      for (final e in file.xrefEntries.entries) {
        if (offsets.containsKey(e.key)) continue;
        if (e.value.type == 1) {
          offsets[e.key] = (e.value.offset, e.value.gen);
        } else if (e.value.type == 2) {
          compressed[e.key] = e.value;
        }
      }
    }

    if (file.newestSectionIsStream || compressed.isNotEmpty) {
      final xrefRef = alloc();
      final xrefOffset = baseLength + out.length;
      offsets[xrefRef.num] = (xrefOffset, 0);
      final nums = {...offsets.keys, ...compressed.keys}.toList()..sort();
      final index = <int>[];
      final data = BytesBuilder(copy: false);
      var runStart = -1, runLen = 0, prev = -2;
      for (final num in nums) {
        if (num != prev + 1) {
          if (runStart >= 0) index.addAll([runStart, runLen]);
          runStart = num;
          runLen = 0;
        }
        runLen++;
        prev = num;
        final c = compressed[num];
        if (c != null) {
          data.add([2, ...[24, 16, 8, 0].map((s) => (c.streamNum >> s) & 0xFF), (c.index >> 8) & 0xFF, c.index & 0xFF]);
        } else {
          final (off, gen) = offsets[num]!;
          data.add([1, ...[24, 16, 8, 0].map((s) => (off >> s) & 0xFF), (gen >> 8) & 0xFF, gen & 0xFF]);
        }
      }
      if (runStart >= 0) index.addAll([runStart, runLen]);
      final dict = PdfDict({
        'Type': pdfName('XRef'),
        'Size': PdfNum(_next),
        'W': pdfNumbers([1, 4, 2]),
        'Index': pdfNumbers(index),
        ...trailer.entries,
      });
      out.add(latin1.encode('${xrefRef.num} 0 obj\n'));
      writePdfObject(out, PdfStream(dict, data.takeBytes()));
      out.add(latin1.encode('\nendobj\nstartxref\n$xrefOffset\n%%EOF\n'));
    } else {
      final xrefOffset = baseLength + out.length;
      trailer['Size'] = PdfNum(_next);
      final nums = offsets.keys.toList()..sort();
      // Every section starts with the free-list head so strict readers do
      // not try to "repair" a section that does not begin at object 0.
      final sb = StringBuffer('xref\n0 1\n0000000000 65535 f\r\n');
      var i = 0;
      while (i < nums.length) {
        var j = i;
        while (j + 1 < nums.length && nums[j + 1] == nums[j] + 1) {
          j++;
        }
        sb.write('${nums[i]} ${j - i + 1}\n');
        for (var k = i; k <= j; k++) {
          final (off, gen) = offsets[nums[k]]!;
          sb.write('${off.toString().padLeft(10, '0')} ${gen.toString().padLeft(5, '0')} n\r\n');
        }
        i = j + 1;
      }
      out.add(latin1.encode(sb.toString()));
      out.add(latin1.encode('trailer\n'));
      writePdfObject(out, trailer);
      out.add(latin1.encode('\nstartxref\n$xrefOffset\n%%EOF\n'));
    }
    return out.takeBytes();
  }
}

// ---------------------------------------------------------------------------
// Detection helpers
// ---------------------------------------------------------------------------

bool _isLuminaAnnot(PdfDict? d) {
  if (d == null) return false;
  if (d.containsKey('LuminaData')) return true;
  final nm = d['NM'];
  return nm is PdfStr && nm.text.startsWith(_kNmPrefix);
}

/// Returns Lumina's base offset when the newest revisions were written by it.
const _revisionPrefix = '\n%Lumina-Revision-SHA256 ';
const _sealLength = _revisionPrefix.length + 64 + 1;

int? _luminaBaseOf(PdfFile file, Uint8List bytes) {
  if (file.reconstructed || file.isEncrypted) return null;
  final base = file.trailer['LuminaBase'];
  final rev = file.trailer['LuminaRev'];
  final prev = file.trailer['Prev'];
  if (base is! PdfNum || rev is! PdfStr || prev is! PdfNum ||
      !RegExp(r'^[0-9a-f]{16}$').hasMatch(rev.text)) {
    return null;
  }
  final b = base.intValue;
  if (b <= 0 || b > file.startXref || b >= bytes.length || prev.intValue >= b) return null;
  // The base must end a revision: "%%EOF" followed by optional whitespace.
  var p = b - 1;
  while (p > 0 && (bytes[p] == 0x0A || bytes[p] == 0x0D || bytes[p] == 0x20)) {
    p--;
  }
  if (p < 4) return null;
  final tail = latin1.decode(bytes.sublist(p - 4, p + 1));
  if (tail != '%%EOF') return null;
  final previousEnd = latin1.decode(Uint8List.sublistView(bytes, math.max(0, p - 100), p + 1));
  final previousStart = RegExp(r'startxref\s+(\d+)\s+%%EOF$').firstMatch(previousEnd);
  if (int.tryParse(previousStart?.group(1) ?? '') != prev.intValue) return null;
  final end = latin1.decode(Uint8List.sublistView(bytes, math.max(b, bytes.length - 100)));
  final finalStart = RegExp(r'startxref\s+(\d+)\s+%%EOF\s*$').firstMatch(end);
  if (int.tryParse(finalStart?.group(1) ?? '') != file.startXref) return null;

  // Legacy revisions have no seal. Keep their bytes: removing the editable
  // annotations by incremental update still preserves unrelated PDF edits.
  if (bytes.length < b + _sealLength) return null;
  final prefix = latin1.decode(Uint8List.sublistView(bytes, b, b + _sealLength));
  if (!prefix.startsWith(_revisionPrefix) || !prefix.endsWith('\n')) return null;
  final digest = sha256.convert(Uint8List.sublistView(bytes, b + _sealLength));
  return prefix == '$_revisionPrefix$digest\n' ? b : null;
}

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

abstract final class PdfAnnotationIO {
  /// Reads every annotation a PDF carries.
  static EmbeddedAnnotations scan(Uint8List bytes) => _scan(PdfFile.parse(bytes), bytes);

  /// The render copy and annotation metadata share one parsed cross-reference table.
  static (EmbeddedAnnotations, Uint8List) prepareForViewing(Uint8List bytes) {
    final file = PdfFile.parse(bytes);
    final embedded = _scan(file, bytes);
    final render = embedded.lumina.isEmpty ? bytes : _renderParsed(file, bytes, embedded.luminaBase);
    return (embedded, render);
  }

  static EmbeddedAnnotations _scan(PdfFile file, Uint8List bytes) {
    if (file.isEncrypted) {
      return EmbeddedAnnotations(
        lumina: const [],
        foreign: const [],
        hash: null,
        luminaBase: null,
        encrypted: true,
        reconstructed: file.reconstructed,
        pageCount: _safePageCount(file),
      );
    }
    final pages = file.pages();
    final lumina = <PdfAnnotation>[];
    final foreign = <ForeignAnnotation>[];
    final fingerprints = <String>[];
    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      final mapper = PageMapper(page);
      final annots = file.resolve(page.dict['Annots']);
      if (annots is! PdfArray) continue;
      for (final item in annots.items) {
        final d = file.resolveDict(item);
        if (d == null) continue;
        if (_isLuminaAnnot(d)) {
          final data = file.resolve(d['LuminaData']);
          if (data is! PdfStr) continue;
          try {
            final raw = utf8.decode(data.bytes, allowMalformed: true);
            final json = jsonDecode(raw) as Map<String, dynamic>;
            json['pageNumber'] = i + 1;
            lumina.add(PdfAnnotation.fromJson(json));
            fingerprints.add(raw);
          } catch (_) {}
          continue;
        }
        final subtype = (file.resolve(d['Subtype']) as PdfName?)?.name ?? '';
        if (const {'Link', 'Widget', 'Popup', 'Annot', 'PrinterMark', 'TrapNet', 'Watermark'}.contains(subtype)) {
          continue;
        }
        foreign.add(_readForeign(file, d, subtype, mapper, i + 1));
      }
    }
    final hash = _hash(fingerprints);
    return EmbeddedAnnotations(
      lumina: lumina,
      foreign: foreign,
      hash: hash,
      luminaBase: _luminaBaseOf(file, bytes),
      encrypted: false,
      reconstructed: file.reconstructed,
      pageCount: pages.length,
    );
  }

  static String? _hash(List<String> encoded) {
    if (encoded.isEmpty) return null;
    encoded.sort();
    return sha1.convert(utf8.encode(encoded.join('\u0001'))).toString();
  }

  static int _safePageCount(PdfFile file) {
    try {
      return file.pages().length;
    } catch (_) {
      return 0;
    }
  }

  static ForeignAnnotation _readForeign(PdfFile file, PdfDict d, String subtype, PageMapper mapper, int page) {
    String text(String key) {
      final v = file.resolve(d[key]);
      return v is PdfStr ? v.text : '';
    }

    Rect bounds = Rect.zero;
    final rect = file.resolve(d['Rect']);
    if (rect is PdfArray && rect.length >= 4) {
      final v = rect.items.map((e) => (file.resolve(e) as PdfNum?)?.doubleValue ?? 0).toList();
      bounds = mapper.normRectOfUser(Rect.fromLTRB(v[0], v[1], v[2], v[3]));
    }
    final quads = <Rect>[];
    final qp = file.resolve(d['QuadPoints']);
    if (qp is PdfArray) {
      final v = qp.items.map((e) => (file.resolve(e) as PdfNum?)?.doubleValue ?? 0).toList();
      for (var k = 0; k + 7 < v.length; k += 8) {
        final xs = [v[k], v[k + 2], v[k + 4], v[k + 6]];
        final ys = [v[k + 1], v[k + 3], v[k + 5], v[k + 7]];
        quads.add(mapper.normRectOfUser(Rect.fromLTRB(xs.reduce(math.min), ys.reduce(math.min), xs.reduce(math.max), ys.reduce(math.max))));
      }
    }
    int? color;
    final c = file.resolve(d['C']);
    if (c is PdfArray && c.length == 3) {
      final v = c.items.map((e) => ((file.resolve(e) as PdfNum?)?.doubleValue ?? 0).clamp(0.0, 1.0)).toList();
      color = 0xFF000000 | ((v[0] * 255).round() << 16) | ((v[1] * 255).round() << 8) | (v[2] * 255).round();
    }
    return ForeignAnnotation(
      pageNumber: page,
      subtype: subtype,
      contents: text('Contents'),
      author: text('T'),
      bounds: bounds,
      quads: quads,
      colorValue: color,
      modified: text('M'),
    );
  }

  /// Bytes for the on-screen renderer: the document without Lumina's own
  /// annotations (Lumina draws those live so they stay editable).
  static Uint8List renderBytes(Uint8List bytes) {
    final file = PdfFile.parse(bytes);
    if (file.isEncrypted) return bytes;
    return _renderParsed(file, bytes, _luminaBaseOf(file, bytes));
  }

  static Uint8List _renderParsed(PdfFile file, Uint8List bytes, int? luminaBase) {
    var base = bytes;
    if (luminaBase != null) {
      base = Uint8List.sublistView(bytes, 0, luminaBase);
      file = PdfFile.parse(base);
    }
    final update = _Update(file, base.length);
    _rewritePages(file, update, const {}, null);
    if (update.isEmpty) return base;
    final tail = update.build(const {});
    return (BytesBuilder(copy: false)
          ..add(base)
          ..add(tail))
        .takeBytes();
  }

  /// Returns the full new file with [annotations] written in.
  static Uint8List write(
    Uint8List bytes,
    List<PdfAnnotation> annotations, {
    AnnotationWriteOptions options = const AnnotationWriteOptions(),
  }) => writeWithHash(bytes, annotations, options: options).bytes;

  static ({Uint8List bytes, String? hash}) writeWithHash(
    Uint8List bytes,
    List<PdfAnnotation> annotations, {
    AnnotationWriteOptions options = const AnnotationWriteOptions(),
  }) {
    var file = PdfFile.parse(bytes);
    if (file.isEncrypted) {
      throw PdfFormatError('该 PDF 已加密，无法写入批注');
    }
    var base = bytes;
    final luminaBase = _luminaBaseOf(file, bytes);
    if (luminaBase != null) {
      base = Uint8List.sublistView(bytes, 0, luminaBase);
      file = PdfFile.parse(base);
    }
    final pages = file.pages();
    if (file.reconstructed) throw PdfFormatError('该 PDF 需要修复，仅支持只读打开');
    final update = _Update(file, base.length + _sealLength);
    final byPage = <int, List<PdfAnnotation>>{};
    for (final a in annotations) {
      if (a.pageNumber < 1 || a.pageNumber > pages.length) continue;
      byPage.putIfAbsent(a.pageNumber, () => []).add(a);
    }
    final fingerprints = <String>[];
    final written = <PdfAnnotation>[];
    _rewritePages(file, update, byPage, options, pages: pages, fingerprints: fingerprints, written: written);
    if (file.reconstructed) throw PdfFormatError('无法安全更新修复过的 PDF 对象');
    if (options.appendIndexPages && written.isNotEmpty) {
      _appendIndexPages(file, update, pages, written, options);
    }
    final rev = sha1.convert(utf8.encode('${DateTime.now().microsecondsSinceEpoch}${annotations.length}')).toString();
    final tail = update.build({
      'LuminaBase': PdfNum(base.length),
      'LuminaRev': PdfStr.ascii(rev.substring(0, 16)),
    });
    final output = (BytesBuilder(copy: false)
          ..add(base)
          ..add(latin1.encode('$_revisionPrefix${sha256.convert(tail)}\n'))
          ..add(tail))
        .takeBytes();
    return (bytes: output, hash: _hash(fingerprints));
  }

  /// Removes everything Lumina wrote. Returns the original bytes exactly when
  /// the newest revisions are Lumina's own.
  static Uint8List removeLumina(Uint8List bytes) {
    final file = PdfFile.parse(bytes);
    if (file.reconstructed || file.isEncrypted) throw PdfFormatError('无法安全还原此 PDF');
    final luminaBase = _luminaBaseOf(file, bytes);
    if (luminaBase != null) {
      final base = Uint8List.fromList(Uint8List.sublistView(bytes, 0, luminaBase));
      final again = PdfFile.parse(base);
      final update = _Update(again, base.length);
      _rewritePages(again, update, const {}, null);
      if (again.reconstructed || again.isEncrypted) throw PdfFormatError('无法安全还原此 PDF');
      if (update.isEmpty) return base;
      return (BytesBuilder(copy: false)
            ..add(base)
            ..add(update.build(const {})))
          .takeBytes();
    }
    final update = _Update(file, bytes.length);
    _rewritePages(file, update, const {}, null);
    if (file.reconstructed) throw PdfFormatError('无法安全还原此 PDF');
    if (update.isEmpty) return bytes;
    return (BytesBuilder(copy: false)
          ..add(bytes)
          ..add(update.build(const {})))
        .takeBytes();
  }

  static void _rewritePages(
    PdfFile file,
    _Update update,
    Map<int, List<PdfAnnotation>> byPage,
    AnnotationWriteOptions? options, {
    List<PdfPageNode>? pages,
    List<String>? fingerprints,
    List<PdfAnnotation>? written,
  }) {
    pages ??= file.pages();
    for (var i = 0; i < pages.length; i++) {
      final page = pages[i];
      final existing = file.resolve(page.dict['Annots']);
      final kept = <PdfObj>[];
      var removed = false;
      if (existing is PdfArray) {
        for (final item in existing.items) {
          if (_isLuminaAnnot(file.resolveDict(item))) {
            removed = true;
          } else {
            kept.add(item);
          }
        }
      }
      final adds = byPage[i + 1] ?? const <PdfAnnotation>[];
      if (!removed && adds.isEmpty) continue;
      final mapper = PageMapper(page);
      final newRefs = <PdfObj>[];
      for (final a in adds) {
        final encoded = jsonEncode(a.toJson());
        final ref = _writeAnnotation(update, page.ref, mapper, a, options ?? const AnnotationWriteOptions(), encoded);
        if (ref != null) {
          newRefs.add(ref);
          fingerprints?.add(encoded);
          written?.add(a);
        }
      }
      final dict = page.dict.copy();
      final all = [...kept, ...newRefs];
      if (all.isEmpty) {
        dict.remove('Annots');
      } else {
        dict['Annots'] = PdfArray(all);
      }
      update.put(page.ref, dict);
    }
  }

  // -------------------------------------------------------------------------
  // Annotation objects
  // -------------------------------------------------------------------------

  static PdfRef? _writeAnnotation(
    _Update u,
    PdfRef pageRef,
    PageMapper m,
    PdfAnnotation a,
    AnnotationWriteOptions o,
    String encoded,
  ) {
    final author = a.author.isNotEmpty ? a.author : o.author;
    final quote = o.quoteResolver?.call(a) ?? '';
    final common = <String, PdfObj>{
      'Type': pdfName('Annot'),
      'P': pageRef,
      'NM': PdfStr.ascii('$_kNmPrefix${a.id}'),
      'T': PdfStr.text(author),
      'M': PdfStr.ascii(_pdfDate(a.updatedAt)),
      'CreationDate': PdfStr.ascii(_pdfDate(a.createdAt)),
      'F': const PdfNum(4),
      'Subj': PdfStr.text(a.typeLabel),
      'LuminaData': PdfStr(Uint8List.fromList(utf8.encode(encoded))),
    };

    switch (a) {
      case TextMarkupAnnotation():
        return _writeMarkup(u, m, a, common, quote);
      case InkAnnotation():
        return _writeInk(u, m, a, common);
      case ShapeAnnotation():
        return _writeShape(u, m, a, common);
      case StickyNoteAnnotation():
        return _writeNote(u, m, a, common, quote);
      case TextBoxAnnotation():
        return _writeFreeText(u, m, a, common);
    }
  }

  static String _markupContents(TextMarkupAnnotation a, String resolvedQuote) {
    final quote = a.quotedText.trim().isNotEmpty ? a.quotedText.trim() : resolvedQuote.trim();
    final comment = a.comment.trim();
    if (comment.isEmpty) return quote;
    if (quote.isEmpty) return comment;
    return '$comment\n\n—— 原文：$quote';
  }

  static PdfRef _appearance(_Update u, Rect bbox, Uint8List content, {PdfDict? resources, List<double>? matrix}) {
    final dict = PdfDict({
      'Type': pdfName('XObject'),
      'Subtype': pdfName('Form'),
      'FormType': const PdfNum(1),
      'BBox': pdfNumbers([bbox.left, bbox.top, bbox.right, bbox.bottom]),
      if (matrix != null) 'Matrix': pdfNumbers(matrix),
      'Resources': resources ?? PdfDict(),
    });
    return u.add(PdfStream(dict, content));
  }

  static PdfDict _gs({String? blend, double? fillAlpha, double? strokeAlpha}) => PdfDict({
    'ExtGState': PdfDict({
      'G0': PdfDict({
        'Type': pdfName('ExtGState'),
        if (blend != null) 'BM': pdfName(blend),
        if (fillAlpha != null) 'ca': PdfNum(fillAlpha),
        if (strokeAlpha != null) 'CA': PdfNum(strokeAlpha),
      }),
    }),
  });

  static Rect _userBounds(Iterable<Offset> pts, double pad) {
    var minX = double.infinity, minY = double.infinity, maxX = -double.infinity, maxY = -double.infinity;
    for (final p in pts) {
      minX = math.min(minX, p.dx);
      minY = math.min(minY, p.dy);
      maxX = math.max(maxX, p.dx);
      maxY = math.max(maxY, p.dy);
    }
    if (minX == double.infinity) return Rect.zero;
    return Rect.fromLTRB(minX - pad, minY - pad, maxX + pad, maxY + pad);
  }

  static PdfArray _rectArray(Rect r) => pdfNumbers([r.left, r.top, r.right, r.bottom]);

  static PdfRef? _writeMarkup(_Update u, PageMapper m, TextMarkupAnnotation a, Map<String, PdfObj> common, String quote) {
    if (a.rects.isEmpty) return null;
    final quads = <double>[];
    final cs = _Cs()..op('/G0 gs');
    final allPts = <Offset>[];
    for (final r in a.rects) {
      final user = m.userRectOf(r.asRect);
      allPts
        ..add(user.topLeft)
        ..add(user.bottomRight);
      // Acrobat order: upper-left, upper-right, lower-left, lower-right.
      quads.addAll([user.left, user.bottom, user.right, user.bottom, user.left, user.top, user.right, user.top]);
      switch (a.markupKind) {
        case TextMarkupKind.highlight:
          cs.fillRgb(a.colorValue);
          final inflated = user.inflate(math.min(user.width, user.height) * 0.04);
          cs.roundRect(inflated, math.min(inflated.height, inflated.width) * 0.12);
          cs.op('f');
        case TextMarkupKind.underline || TextMarkupKind.strikethrough:
          // Draw the line in display space so it follows the reading direction.
          final n = r.asRect;
          final lineH = (n.height * m.displayHeight * 0.075).clamp(0.6, 3.0) / m.displayHeight;
          final y = a.markupKind == TextMarkupKind.underline ? n.bottom - lineH * 0.6 : n.center.dy;
          final band = Rect.fromLTRB(n.left, y - lineH / 2, n.right, y + lineH / 2);
          cs.fillRgb(a.colorValue);
          cs.polygon([
            m.toUserOffset(band.topLeft),
            m.toUserOffset(band.topRight),
            m.toUserOffset(band.bottomRight),
            m.toUserOffset(band.bottomLeft),
          ]);
          cs.op('f');
      }
    }
    final rect = _userBounds(allPts, 2);
    final subtype = switch (a.markupKind) {
      TextMarkupKind.highlight => 'Highlight',
      TextMarkupKind.underline => 'Underline',
      TextMarkupKind.strikethrough => 'StrikeOut',
    };
    final ap = _appearance(
      u,
      rect,
      cs.bytes,
      resources: _gs(blend: a.markupKind == TextMarkupKind.highlight ? 'Multiply' : null),
    );
    final opacity = a.markupKind == TextMarkupKind.highlight ? a.opacity.clamp(0.15, 0.72) : a.opacity.clamp(0.45, 1.0);
    return u.add(PdfDict({
      ...common,
      'Subtype': pdfName(subtype),
      'Rect': _rectArray(rect),
      'QuadPoints': pdfNumbers(quads),
      'C': _colorArray(a.colorValue),
      'CA': PdfNum(opacity),
      'Contents': PdfStr.text(_markupContents(a, quote)),
      'AP': PdfDict({'N': ap}),
    }));
  }

  static PdfRef? _writeInk(_Update u, PageMapper m, InkAnnotation a, Map<String, PdfObj> common) {
    if (a.points.isEmpty) return null;
    final widthPt = (a.strokeWidth * m.refScale).clamp(0.3, 60.0);
    final displayPts = [for (final p in a.points) Offset(p.x * m.displayWidth, p.y * m.displayHeight)];
    final userPts = [for (final p in displayPts) m.displayPtToUser(p)];
    final cs = _Cs()..op('/G0 gs');
    if (a.hasPressure && !a.isHighlighter && displayPts.length > 1) {
      final smooth = InkGeometry.smooth(displayPts);
      final radii = [for (var i = 0; i < smooth.length; i++) InkGeometry.radiusFor(widthPt, a.points[i.clamp(0, a.points.length - 1)].pressure)];
      final outline = InkGeometry.outline(smooth, radii).map(m.displayPtToUser).toList();
      cs.fillRgb(a.colorValue);
      cs.polygon(outline);
      cs.op('f');
    } else {
      cs
        ..strokeRgb(a.colorValue)
        ..lineWidth(widthPt)
        ..op(a.isHighlighter ? '2 J 1 j' : '1 J 1 j');
      if (userPts.length == 1) {
        cs
          ..moveTo(userPts.first)
          ..lineTo(userPts.first + const Offset(0.01, 0));
      } else {
        cs.moveTo(userPts.first);
        if (userPts.length == 2) {
          cs.lineTo(userPts[1]);
        } else {
          var cur = userPts.first;
          for (var i = 1; i < userPts.length - 1; i++) {
            final c = userPts[i];
            final mid = Offset((c.dx + userPts[i + 1].dx) / 2, (c.dy + userPts[i + 1].dy) / 2);
            cs.curveTo(cur + (c - cur) * (2 / 3), mid + (c - mid) * (2 / 3), mid);
            cur = mid;
          }
          cs.lineTo(userPts.last);
        }
      }
      cs.op('S');
    }
    final rect = _userBounds(userPts, widthPt);
    final ap = _appearance(u, rect, cs.bytes, resources: _gs(blend: a.isHighlighter ? 'Multiply' : null));
    final opacity = a.isHighlighter ? a.opacity.clamp(0.18, 0.55) : a.opacity.clamp(0.15, 1.0);
    return u.add(PdfDict({
      ...common,
      'Subtype': pdfName('Ink'),
      'Rect': _rectArray(rect),
      'InkList': PdfArray([pdfNumbers(userPts.expand((p) => [p.dx, p.dy]))]),
      'BS': PdfDict({'W': PdfNum(widthPt), 'S': pdfName('S')}),
      'C': _colorArray(a.colorValue),
      'CA': PdfNum(opacity),
      if (a.comment.trim().isNotEmpty) 'Contents': PdfStr.text(a.comment.trim()),
      'AP': PdfDict({'N': ap}),
    }));
  }

  static PdfRef? _writeShape(_Update u, PageMapper m, ShapeAnnotation a, Map<String, PdfObj> common) {
    final w = (a.strokeWidth * m.refScale).clamp(0.3, 36.0);
    final p1 = m.toUserOffset(Offset(a.start.x, a.start.y));
    final p2 = m.toUserOffset(Offset(a.end.x, a.end.y));
    final cs = _Cs();
    final opacity = a.opacity.clamp(0.15, 1.0);
    PdfDict resources;
    String subtype;
    final extra = <String, PdfObj>{};
    Rect rect;
    if (a.shapeKind.isLinear) {
      subtype = 'Line';
      cs
        ..strokeRgb(a.colorValue)
        ..lineWidth(w)
        ..op('1 J 1 j')
        ..moveTo(p1)
        ..lineTo(p2)
        ..op('S');
      final pts = [p1, p2];
      if (a.shapeKind == AnnotationShapeKind.arrow) {
        // Arrow head drawn in display space so its proportions match the app.
        final d1 = Offset(a.start.x * m.displayWidth, a.start.y * m.displayHeight);
        final d2 = Offset(a.end.x * m.displayWidth, a.end.y * m.displayHeight);
        final delta = d2 - d1;
        if (delta.distance > 2) {
          final angle = math.atan2(delta.dy, delta.dx);
          final headLen = (13.0 * m.refScale + w * 1.4).clamp(5.0, 36.0);
          const spread = 0.46;
          final l = m.displayPtToUser(Offset(d2.dx - headLen * math.cos(angle - spread), d2.dy - headLen * math.sin(angle - spread)));
          final r = m.displayPtToUser(Offset(d2.dx - headLen * math.cos(angle + spread), d2.dy - headLen * math.sin(angle + spread)));
          cs
            ..moveTo(l)
            ..lineTo(p2)
            ..lineTo(r)
            ..op('S');
          pts.addAll([l, r]);
        }
        extra['LE'] = PdfArray([pdfName('None'), pdfName('OpenArrow')]);
      }
      extra['L'] = pdfNumbers([p1.dx, p1.dy, p2.dx, p2.dy]);
      rect = _userBounds(pts, w + 2);
      resources = PdfDict();
    } else {
      final box = Rect.fromPoints(p1, p2);
      subtype = a.shapeKind == AnnotationShapeKind.ellipse ? 'Circle' : 'Square';
      cs.op('/G0 gs');
      void path() {
        switch (a.shapeKind) {
          case AnnotationShapeKind.ellipse:
            cs.ellipse(box);
          case AnnotationShapeKind.roundedRect:
            cs.roundRect(box, 10 * m.refScale);
          default:
            cs.op('${formatPdfNumber(box.left)} ${formatPdfNumber(box.top)} ${formatPdfNumber(box.width)} ${formatPdfNumber(box.height)} re');
        }
      }

      if (a.filled) {
        cs.fillRgb(a.colorValue);
        path();
        cs.op('f');
      }
      cs
        ..op('/G1 gs')
        ..strokeRgb(a.colorValue)
        ..lineWidth(w)
        ..op('1 j');
      path();
      cs.op('S');
      resources = PdfDict({
        'ExtGState': PdfDict({
          'G0': PdfDict({'Type': pdfName('ExtGState'), 'ca': const PdfNum(0.22)}),
          'G1': PdfDict({'Type': pdfName('ExtGState'), 'CA': const PdfNum(1)}),
        }),
      });
      rect = box.inflate(w / 2 + 1);
      extra['RD'] = pdfNumbers([w / 2 + 1, w / 2 + 1, w / 2 + 1, w / 2 + 1]);
      if (a.filled) extra['IC'] = _colorArray(a.colorValue);
    }
    final ap = _appearance(u, rect, cs.bytes, resources: resources);
    return u.add(PdfDict({
      ...common,
      'Subtype': pdfName(subtype),
      'Rect': _rectArray(rect),
      'BS': PdfDict({'W': PdfNum(w), 'S': pdfName('S')}),
      'C': _colorArray(a.colorValue),
      'CA': PdfNum(opacity),
      ...extra,
      if (a.comment.trim().isNotEmpty) 'Contents': PdfStr.text(a.comment.trim()),
      'AP': PdfDict({'N': ap}),
    }));
  }

  static PdfRef _writeNote(_Update u, PageMapper m, StickyNoteAnnotation a, Map<String, PdfObj> common, String quote) {
    const size = 22.0;
    // Icon drawn upright in a local frame, rotated into user space by /Matrix.
    final cs = _Cs()
      ..fillRgb(a.colorValue)
      ..strokeRgb(0xFF3A3A3C)
      ..lineWidth(0.8);
    cs.roundRect(const Rect.fromLTWH(1, 4, 20, 17), 4.5);
    cs.op('B');
    cs.polygon(const [Offset(5, 4.5), Offset(5, 0.8), Offset(9.5, 4.5)]);
    cs.op('B');
    cs
      ..strokeRgb(0xFF3A3A3C)
      ..lineWidth(1.1);
    for (final y in const [15.5, 12.0, 8.5]) {
      cs
        ..moveTo(Offset(5, y))
        ..lineTo(Offset(y == 8.5 ? 12 : 17, y))
        ..op('S');
    }
    final center = Offset(a.position.x * m.displayWidth, a.position.y * m.displayHeight);
    final corners = [
      center + const Offset(-size / 2, -size / 2),
      center + const Offset(size / 2, -size / 2),
      center + const Offset(size / 2, size / 2),
      center + const Offset(-size / 2, size / 2),
    ].map(m.displayPtToUser);
    final rect = _userBounds(corners, 0);
    final ap = _appearance(u, const Rect.fromLTWH(0, 0, size, size), cs.bytes, matrix: m.uprightMatrix);
    final parts = [
      if (a.title.trim().isNotEmpty) a.title.trim(),
      if (a.content.trim().isNotEmpty) a.content.trim(),
    ];
    final q = a.quotedText.trim().isNotEmpty ? a.quotedText.trim() : quote.trim();
    if (q.isNotEmpty) parts.add('—— 原文：$q');
    return u.add(PdfDict({
      ...common,
      'Subtype': pdfName('Text'),
      'Rect': _rectArray(rect),
      'Name': pdfName('Comment'),
      'Open': const PdfBool(false),
      'C': _colorArray(a.colorValue),
      'Contents': PdfStr.text(parts.join('\n\n')),
      'AP': PdfDict({'N': ap}),
    }));
  }

  static PdfRef? _writeFreeText(_Update u, PageMapper m, TextBoxAnnotation a, Map<String, PdfObj> common) {
    if (a.text.trim().isEmpty) return null;
    final fontSize = (a.fontSize * m.refScale).clamp(4.0, 72.0);
    final padX = 6 * m.refScale;
    final padY = 4 * m.refScale;
    final maxW = (a.maxWidth * m.displayWidth).clamp(30.0, m.displayWidth);
    final lines = CjkText.wrap(a.text, maxW - padX * 2, fontSize);
    final lineH = fontSize * 1.35;
    final textW = lines.fold<double>(0, (w, l) => math.max(w, CjkText.width(l, fontSize)));
    final boxW = math.min(maxW, textW + padX * 2);
    final boxH = lines.length * lineH + padY * 2;
    final font = u.cjkFont();
    final cs = _Cs();
    if (a.hasBackground) {
      cs
        ..op('/G0 gs')
        ..op('1 1 1 rg')
        ..roundRect(Rect.fromLTWH(0, 0, boxW, boxH), 6 * m.refScale)
        ..op('f')
        ..op('/G1 gs')
        ..strokeRgb(a.colorValue)
        ..lineWidth(0.8)
        ..roundRect(Rect.fromLTWH(0.4, 0.4, boxW - 0.8, boxH - 0.8), 6 * m.refScale)
        ..op('S');
    }
    cs
      ..op('/G2 gs')
      ..op('BT')
      ..fillRgb(a.colorValue)
      ..op('/F1 ${formatPdfNumber(fontSize)} Tf');
    for (var i = 0; i < lines.length; i++) {
      final y = boxH - padY - fontSize * 0.98 - i * lineH;
      cs.op('1 0 0 1 ${formatPdfNumber(padX)} ${formatPdfNumber(y)} Tm');
      cs.op('${CjkText.hex(lines[i])} Tj');
    }
    cs.op('ET');
    final topLeft = Offset(a.position.x * m.displayWidth, a.position.y * m.displayHeight);
    final corners = [
      topLeft,
      topLeft + Offset(boxW, 0),
      topLeft + Offset(boxW, boxH),
      topLeft + Offset(0, boxH),
    ].map(m.displayPtToUser);
    final rect = _userBounds(corners, 0);
    final resources = PdfDict({
      'Font': PdfDict({'F1': font}),
      'ExtGState': PdfDict({
        'G0': PdfDict({'Type': pdfName('ExtGState'), 'ca': const PdfNum(0.9)}),
        'G1': PdfDict({'Type': pdfName('ExtGState'), 'CA': const PdfNum(0.45)}),
        'G2': PdfDict({'Type': pdfName('ExtGState'), 'ca': PdfNum(a.opacity.clamp(0.2, 1.0)), 'CA': const PdfNum(1)}),
      }),
    });
    final ap = _appearance(u, Rect.fromLTWH(0, 0, boxW, boxH), cs.bytes, resources: resources, matrix: m.uprightMatrix);
    return u.add(PdfDict({
      ...common,
      'Subtype': pdfName('FreeText'),
      'Rect': _rectArray(rect),
      'Contents': PdfStr.text(a.text),
      'DA': PdfStr.ascii('${_rgb(a.colorValue)} rg /LuminaCJK ${formatPdfNumber(fontSize)} Tf'),
      'C': _colorArray(a.colorValue),
      'Rotate': PdfNum(m.rotation),
      'AP': PdfDict({'N': ap}),
    }));
  }

  // -------------------------------------------------------------------------
  // AI-readable index pages
  // -------------------------------------------------------------------------

  static void _appendIndexPages(
    PdfFile file,
    _Update u,
    List<PdfPageNode> pages,
    List<PdfAnnotation> annotations,
    AnnotationWriteOptions o,
  ) {
    final catalog = file.resolveDict(file.trailer['Root']);
    final pagesRef = catalog?['Pages'];
    if (pagesRef is! PdfRef) return;
    final root = file.resolveDict(pagesRef);
    if (root == null) return;
    final font = u.cjkFont();

    const pageW = 595.28, pageH = 841.89, margin = 50.0, bodySize = 10.5, titleSize = 18.0;
    const lineH = bodySize * 1.55;
    final maxW = pageW - margin * 2;

    final sorted = [...annotations]..sort((a, b) {
      final p = a.pageNumber.compareTo(b.pageNumber);
      if (p != 0) return p;
      final ay = a.bounds.top, by = b.bounds.top;
      return ay.compareTo(by);
    });

    final newPages = <PdfRef>[];
    _Cs? cs;
    var y = 0.0;
    var links = <PdfObj>[];
    final pageRefsForLinks = <(PdfRef, List<PdfObj>)>[];

    void finishPage() {
      final c = cs;
      if (c == null) return;
      final contentRef = u.add(PdfStream(PdfDict(), c.bytes));
      final ref = u.alloc();
      pageRefsForLinks.add((ref, links));
      u.put(
        ref,
        PdfDict({
          'Type': pdfName('Page'),
          'Parent': pagesRef,
          'MediaBox': pdfNumbers([0, 0, pageW, pageH]),
          'Resources': PdfDict({'Font': PdfDict({'F1': font})}),
          'Contents': contentRef,
          if (links.isNotEmpty) 'Annots': PdfArray(links),
        }),
      );
      newPages.add(ref);
      cs = null;
    }

    void newPage({bool first = false}) {
      finishPage();
      cs = _Cs();
      links = <PdfObj>[];
      y = pageH - margin;
      if (first) {
        cs!
          ..op('BT /F1 ${formatPdfNumber(titleSize)} Tf 0.1 0.1 0.12 rg')
          ..op('1 0 0 1 $margin ${formatPdfNumber(y - titleSize)} Tm ${CjkText.hex('批注索引 · Annotation Index')} Tj ET');
        y -= titleSize + 10;
        final meta = [
          if (o.documentTitle.isNotEmpty) '文档：${o.documentTitle}',
          '共 ${annotations.length} 条批注 · 导出时间 ${_humanDate(DateTime.now())} · 由 Lumina PDF 生成',
          '说明：本页为机器与人均可读取的批注清单，每条批注均已同时以标准 PDF 批注形式保存在对应页面。',
        ];
        for (final line in meta) {
          for (final l in CjkText.wrap(line, maxW, 9.5)) {
            cs!.op('BT /F1 9.5 Tf 0.35 0.35 0.4 rg 1 0 0 1 $margin ${formatPdfNumber(y - 9.5)} Tm ${CjkText.hex(l)} Tj ET');
            y -= 9.5 * 1.5;
          }
        }
        y -= 8;
      }
    }

    void ensure(double needed) {
      if (y - needed < margin) newPage();
    }

    newPage(first: true);
    var index = 0;
    for (final a in sorted) {
      index++;
      final quote = switch (a) {
        TextMarkupAnnotation() => a.quotedText.trim().isNotEmpty ? a.quotedText.trim() : (o.quoteResolver?.call(a) ?? ''),
        StickyNoteAnnotation() => a.quotedText.trim().isNotEmpty ? a.quotedText.trim() : (o.quoteResolver?.call(a) ?? ''),
        _ => o.quoteResolver?.call(a) ?? '',
      };
      final content = switch (a) {
        StickyNoteAnnotation() => [a.title.trim(), a.content.trim()].where((s) => s.isNotEmpty).join('：'),
        TextBoxAnnotation() => a.text.trim(),
        _ => a.comment.trim(),
      };
      final header = '#$index  第 ${a.pageNumber} 页 · ${a.typeLabel} · ${AnnotationColors.nameOf(a.color)} · ${_humanDate(a.updatedAt)}';
      final quoteLines = quote.isEmpty ? <String>[] : CjkText.wrap('原文：$quote', maxW - 12, bodySize);
      final contentLines = content.isEmpty ? <String>[] : CjkText.wrap('批注：$content', maxW - 12, bodySize);
      ensure(lineH * (1 + quoteLines.length + contentLines.length) + 10);

      final c = cs!;
      // Colour chip + header (links to the annotated page).
      c
        ..fillRgb(a.colorValue)
        ..roundRect(Rect.fromLTWH(margin, y - bodySize + 0.5, 8, 8), 2)
        ..op('f');
      c.op('BT /F1 ${formatPdfNumber(bodySize)} Tf 0.12 0.12 0.15 rg 1 0 0 1 ${margin + 14} ${formatPdfNumber(y - bodySize)} Tm ${CjkText.hex(header)} Tj ET');
      final target = pages[a.pageNumber - 1];
      final mapper = PageMapper(target);
      final topUser = mapper.toUser(a.bounds.left, a.bounds.top);
      links.add(PdfDict({
        'Type': pdfName('Annot'),
        'Subtype': pdfName('Link'),
        'Rect': pdfNumbers([margin, y - bodySize - 3, margin + maxW, y + 2]),
        'Border': pdfNumbers([0, 0, 0]),
        'Dest': PdfArray([target.ref, pdfName('XYZ'), PdfNum(topUser.$1 - 20), PdfNum(topUser.$2 + 40), PdfNull.instance]),
      }));
      y -= lineH;
      for (final l in quoteLines) {
        c.op('BT /F1 ${formatPdfNumber(bodySize)} Tf 0.3 0.3 0.34 rg 1 0 0 1 ${margin + 14} ${formatPdfNumber(y - bodySize)} Tm ${CjkText.hex(l)} Tj ET');
        y -= lineH;
      }
      for (final l in contentLines) {
        c.op('BT /F1 ${formatPdfNumber(bodySize)} Tf 0.05 0.05 0.08 rg 1 0 0 1 ${margin + 14} ${formatPdfNumber(y - bodySize)} Tm ${CjkText.hex(l)} Tj ET');
        y -= lineH;
      }
      y -= 8;
    }
    finishPage();
    if (newPages.isEmpty) return;

    final count = (file.resolve(root['Count']) as PdfNum?)?.intValue ?? pages.length;
    final kids = file.resolve(root['Kids']);
    final newRoot = root.copy()
      ..['Kids'] = PdfArray([...(kids is PdfArray ? kids.items : const <PdfObj>[]), ...newPages])
      ..['Count'] = PdfNum(count + newPages.length);
    u.put(pagesRef, newRoot);
  }

  static String _humanDate(DateTime t) {
    final l = t.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }
}
