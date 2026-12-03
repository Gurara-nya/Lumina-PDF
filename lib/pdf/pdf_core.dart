// Minimal, dependency-free PDF object model, parser and serializer.
//
// It reads just enough of a PDF (cross-reference tables and streams, object
// streams, the page tree) to append standards-compliant incremental updates —
// which is how Lumina writes annotations into a PDF without rewriting (or
// risking) any of the original bytes.
import 'dart:convert';
import 'dart:io' show ZLibDecoder;
import 'dart:typed_data';

/// Thrown when a PDF cannot be parsed or updated safely.
class PdfFormatError implements Exception {
  PdfFormatError(this.message);
  final String message;

  @override
  String toString() => 'PdfFormatError: $message';
}

/// A resource limit must stop inspection even when the repair reader could
/// otherwise try the same work again from a different offset.
class _PdfLimitError extends PdfFormatError {
  _PdfLimitError(super.message);
}

// ---------------------------------------------------------------------------
// Object model
// ---------------------------------------------------------------------------

sealed class PdfObj {
  const PdfObj();
}

final class PdfNull extends PdfObj {
  const PdfNull._();
  static const PdfNull instance = PdfNull._();
}

final class PdfBool extends PdfObj {
  const PdfBool(this.value);
  final bool value;
}

final class PdfNum extends PdfObj {
  const PdfNum(this.value, [this.raw]);
  final num value;

  /// Original lexical form, re-emitted verbatim to avoid precision drift.
  final String? raw;

  int get intValue => value.toInt();
  double get doubleValue => value.toDouble();
}

final class PdfName extends PdfObj {
  const PdfName(this.name);

  /// The decoded name, one char per byte (latin-1), without the leading '/'.
  final String name;

  @override
  bool operator ==(Object other) => other is PdfName && other.name == name;

  @override
  int get hashCode => name.hashCode;
}

final class PdfStr extends PdfObj {
  const PdfStr(this.bytes);

  factory PdfStr.text(String text) => PdfStr(encodePdfTextString(text));

  factory PdfStr.ascii(String text) => PdfStr(Uint8List.fromList(latin1.encode(text)));

  final Uint8List bytes;

  String get text => decodePdfTextString(bytes);
}

final class PdfArray extends PdfObj {
  PdfArray([List<PdfObj>? items]) : items = items ?? <PdfObj>[];
  final List<PdfObj> items;

  int get length => items.length;
  PdfObj operator [](int i) => items[i];
}

final class PdfDict extends PdfObj {
  PdfDict([Map<String, PdfObj>? entries]) : entries = entries ?? <String, PdfObj>{};

  /// Keys are names without '/', in insertion order.
  final Map<String, PdfObj> entries;

  PdfObj? operator [](String key) => entries[key];
  void operator []=(String key, PdfObj value) => entries[key] = value;
  bool containsKey(String key) => entries.containsKey(key);
  PdfObj? remove(String key) => entries.remove(key);

  PdfDict copy() => PdfDict(Map<String, PdfObj>.of(entries));
}

final class PdfRef extends PdfObj {
  const PdfRef(this.num, [this.gen = 0]);
  final int num;
  final int gen;

  @override
  bool operator ==(Object other) => other is PdfRef && other.num == num && other.gen == gen;

  @override
  int get hashCode => Object.hash(num, gen);

  @override
  String toString() => '$num $gen R';
}

final class PdfStream extends PdfObj {
  PdfStream(this.dict, this.data);
  final PdfDict dict;

  /// Raw (still encoded) stream bytes.
  final Uint8List data;
}

// ---------------------------------------------------------------------------
// Text strings
// ---------------------------------------------------------------------------

/// Encodes a text string the way PDF readers expect: plain ASCII stays as is,
/// anything else becomes UTF-16BE with a byte-order mark.
Uint8List encodePdfTextString(String text) {
  final ascii = text.codeUnits.every((c) => c >= 0x20 && c < 0x7F || c == 0x0A || c == 0x0D || c == 0x09);
  if (ascii) return Uint8List.fromList(latin1.encode(text));
  final out = BytesBuilder(copy: false)..add(const [0xFE, 0xFF]);
  for (final unit in text.codeUnits) {
    out.add([unit >> 8, unit & 0xFF]);
  }
  return out.takeBytes();
}

String decodePdfTextString(Uint8List bytes) {
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    final units = <int>[];
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      units.add((bytes[i] << 8) | bytes[i + 1]);
    }
    return String.fromCharCodes(units);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    final units = <int>[];
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      units.add(bytes[i] | (bytes[i + 1] << 8));
    }
    return String.fromCharCodes(units);
  }
  if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  return String.fromCharCodes(bytes.map(_pdfDocEncodingToUnicode));
}

int _pdfDocEncodingToUnicode(int b) {
  const table = <int, int>{
    0x80: 0x2022, 0x81: 0x2020, 0x82: 0x2021, 0x83: 0x2026, 0x84: 0x2014, 0x85: 0x2013,
    0x86: 0x0192, 0x87: 0x2044, 0x88: 0x2039, 0x89: 0x203A, 0x8A: 0x2212, 0x8B: 0x2030,
    0x8C: 0x201E, 0x8D: 0x201C, 0x8E: 0x201D, 0x8F: 0x2018, 0x90: 0x2019, 0x91: 0x201A,
    0x92: 0x2122, 0x93: 0xFB01, 0x94: 0xFB02, 0x95: 0x0141, 0x96: 0x0152, 0x97: 0x0160,
    0x98: 0x0178, 0x99: 0x017D, 0x9A: 0x0131, 0x9B: 0x0142, 0x9C: 0x0153, 0x9D: 0x0161,
    0x9E: 0x017E, 0xA0: 0x20AC,
  };
  return table[b] ?? b;
}

// ---------------------------------------------------------------------------
// Lexer / parser
// ---------------------------------------------------------------------------

bool _isWhite(int c) => c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 || c == 0x0C || c == 0x00;

bool _isDelim(int c) =>
    c == 0x28 || c == 0x29 || c == 0x3C || c == 0x3E || c == 0x5B || c == 0x5D ||
    c == 0x7B || c == 0x7D || c == 0x2F || c == 0x25;

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

class PdfParser {
  PdfParser(this.bytes, [this.pos = 0]);

  final Uint8List bytes;
  int pos;

  /// Resolves `/Length` references while reading streams.
  int? Function(PdfRef ref)? lengthResolver;

  bool get atEnd => pos >= bytes.length;

  void skipWhitespace() {
    while (pos < bytes.length) {
      final c = bytes[pos];
      if (_isWhite(c)) {
        pos++;
      } else if (c == 0x25) {
        while (pos < bytes.length && bytes[pos] != 0x0A && bytes[pos] != 0x0D) {
          pos++;
        }
      } else {
        break;
      }
    }
  }

  /// Reads a bare keyword or number token (no delimiters) without consuming
  /// anything when [peek] is true.
  String readToken({bool peek = false}) {
    skipWhitespace();
    final start = pos;
    var p = pos;
    while (p < bytes.length && !_isWhite(bytes[p]) && !_isDelim(bytes[p])) {
      p++;
    }
    final token = latin1.decode(bytes.sublist(start, p));
    if (!peek) pos = p;
    return token;
  }

  bool matchKeyword(String keyword) {
    skipWhitespace();
    final save = pos;
    final token = readToken();
    if (token == keyword) return true;
    pos = save;
    return false;
  }

  int _depth = 0;

  PdfObj parseObject() {
    if (_depth >= 64) throw _PdfLimitError('PDF object nesting exceeds 64');
    _depth++;
    try {
      return _parseObject();
    } finally {
      _depth--;
    }
  }

  PdfObj _parseObject() {
    skipWhitespace();
    if (pos >= bytes.length) throw PdfFormatError('Unexpected end of data');
    final c = bytes[pos];
    switch (c) {
      case 0x2F: // '/'
        return _parseName();
      case 0x28: // '('
        return _parseLiteralString();
      case 0x5B: // '['
        pos++;
        final items = <PdfObj>[];
        while (true) {
          skipWhitespace();
          if (pos >= bytes.length) throw PdfFormatError('Unterminated array');
          if (bytes[pos] == 0x5D) {
            pos++;
            break;
          }
          items.add(parseObject());
        }
        return PdfArray(items);
      case 0x3C: // '<'
        if (pos + 1 < bytes.length && bytes[pos + 1] == 0x3C) {
          return _parseDictOrStream();
        }
        return _parseHexString();
      default:
        if (_isDigit(c) || c == 0x2B || c == 0x2D || c == 0x2E) {
          return _parseNumberOrRef();
        }
        final token = readToken();
        switch (token) {
          case 'true':
            return const PdfBool(true);
          case 'false':
            return const PdfBool(false);
          case 'null':
            return PdfNull.instance;
        }
        if (token.isEmpty) {
          pos++; // skip stray delimiter
          return PdfNull.instance;
        }
        return PdfName('__kw_$token');
    }
  }

  PdfObj _parseNumberOrRef() {
    final token = readToken();
    final value = num.tryParse(token) ?? _lenientNumber(token);
    if (value is int && value >= 0) {
      final save = pos;
      skipWhitespace();
      if (pos < bytes.length && _isDigit(bytes[pos])) {
        final genToken = readToken();
        final gen = int.tryParse(genToken);
        if (gen != null) {
          skipWhitespace();
          if (pos < bytes.length &&
              bytes[pos] == 0x52 && // 'R'
              (pos + 1 >= bytes.length || _isWhite(bytes[pos + 1]) || _isDelim(bytes[pos + 1]))) {
            pos++;
            return PdfRef(value, gen);
          }
        }
      }
      pos = save;
    }
    return PdfNum(value, token);
  }

  num _lenientNumber(String token) {
    // Handles malformed numbers such as "--3" or "0.-5" seen in the wild.
    final cleaned = token.replaceAll(RegExp(r'(?<=.)-'), '').replaceAll('--', '-');
    return num.tryParse(cleaned) ?? 0;
  }

  PdfName _parseName() {
    pos++; // '/'
    final out = <int>[];
    while (pos < bytes.length) {
      final c = bytes[pos];
      if (_isWhite(c) || _isDelim(c)) break;
      if (c == 0x23 && pos + 2 < bytes.length) {
        final hex = int.tryParse(latin1.decode(bytes.sublist(pos + 1, pos + 3)), radix: 16);
        if (hex != null) {
          out.add(hex);
          pos += 3;
          continue;
        }
      }
      out.add(c);
      pos++;
    }
    return PdfName(String.fromCharCodes(out));
  }

  PdfStr _parseLiteralString() {
    pos++; // '('
    final out = BytesBuilder(copy: false);
    var depth = 1;
    while (pos < bytes.length) {
      final c = bytes[pos++];
      if (c == 0x5C) {
        // backslash
        if (pos >= bytes.length) break;
        final e = bytes[pos++];
        switch (e) {
          case 0x6E:
            out.addByte(0x0A);
          case 0x72:
            out.addByte(0x0D);
          case 0x74:
            out.addByte(0x09);
          case 0x62:
            out.addByte(0x08);
          case 0x66:
            out.addByte(0x0C);
          case 0x28 || 0x29 || 0x5C:
            out.addByte(e);
          case 0x0D:
            if (pos < bytes.length && bytes[pos] == 0x0A) pos++;
          case 0x0A:
            break;
          default:
            if (e >= 0x30 && e <= 0x37) {
              var v = e - 0x30;
              for (var k = 0; k < 2 && pos < bytes.length; k++) {
                final d = bytes[pos];
                if (d < 0x30 || d > 0x37) break;
                v = v * 8 + (d - 0x30);
                pos++;
              }
              out.addByte(v & 0xFF);
            } else {
              out.addByte(e);
            }
        }
      } else if (c == 0x28) {
        depth++;
        out.addByte(c);
      } else if (c == 0x29) {
        depth--;
        if (depth == 0) break;
        out.addByte(c);
      } else {
        out.addByte(c);
      }
    }
    return PdfStr(out.takeBytes());
  }

  PdfStr _parseHexString() {
    pos++; // '<'
    final digits = <int>[];
    while (pos < bytes.length && bytes[pos] != 0x3E) {
      final c = bytes[pos++];
      final v = _hexValue(c);
      if (v >= 0) digits.add(v);
    }
    pos++; // '>'
    if (digits.length.isOdd) digits.add(0);
    final out = Uint8List(digits.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = (digits[i * 2] << 4) | digits[i * 2 + 1];
    }
    return PdfStr(out);
  }

  static int _hexValue(int c) {
    if (c >= 0x30 && c <= 0x39) return c - 0x30;
    if (c >= 0x41 && c <= 0x46) return c - 0x37;
    if (c >= 0x61 && c <= 0x66) return c - 0x57;
    return -1;
  }

  PdfObj _parseDictOrStream() {
    pos += 2; // '<<'
    final dict = PdfDict();
    while (true) {
      skipWhitespace();
      if (pos >= bytes.length) throw PdfFormatError('Unterminated dictionary');
      if (bytes[pos] == 0x3E && pos + 1 < bytes.length && bytes[pos + 1] == 0x3E) {
        pos += 2;
        break;
      }
      final key = parseObject();
      if (key is! PdfName) {
        // Corrupt dictionary: skip the token and keep going.
        continue;
      }
      skipWhitespace();
      if (pos < bytes.length && bytes[pos] == 0x3E && pos + 1 < bytes.length && bytes[pos + 1] == 0x3E) {
        dict[key.name] = PdfNull.instance;
        continue;
      }
      dict[key.name] = parseObject();
    }
    // Stream?
    final save = pos;
    skipWhitespace();
    if (_startsWith('stream')) {
      pos += 6;
      if (pos < bytes.length && bytes[pos] == 0x0D) pos++;
      if (pos < bytes.length && bytes[pos] == 0x0A) pos++;
      final start = pos;
      int? length;
      final lengthObj = dict['Length'];
      if (lengthObj is PdfNum) {
        length = lengthObj.intValue;
      } else if (lengthObj is PdfRef) {
        length = lengthResolver?.call(lengthObj);
      }
      var end = -1;
      if (length != null && length >= 0 && start + length <= bytes.length) {
        final probe = PdfParser(bytes, start + length);
        probe.skipWhitespace();
        if (probe._startsWith('endstream')) {
          end = start + length;
          pos = probe.pos + 9;
        }
      }
      if (end < 0) {
        final idx = _indexOf(bytes, 'endstream', start);
        if (idx < 0) throw PdfFormatError('Unterminated stream');
        end = idx;
        // Trim the EOL that precedes `endstream`.
        if (end > start && bytes[end - 1] == 0x0A) end--;
        if (end > start && bytes[end - 1] == 0x0D) end--;
        pos = idx + 9;
      }
      return PdfStream(dict, Uint8List.sublistView(bytes, start, end));
    }
    pos = save;
    return dict;
  }

  bool _startsWith(String keyword) {
    if (pos + keyword.length > bytes.length) return false;
    for (var i = 0; i < keyword.length; i++) {
      if (bytes[pos + i] != keyword.codeUnitAt(i)) return false;
    }
    return true;
  }

  /// Parses `n g obj <object> endobj` at [pos].
  (int, int, PdfObj) parseIndirectObject() {
    final n = int.tryParse(readToken());
    final g = int.tryParse(readToken());
    if (n == null || g == null || !matchKeyword('obj')) {
      throw PdfFormatError('Expected indirect object at $pos');
    }
    final obj = parseObject();
    return (n, g, obj);
  }
}

int _indexOf(Uint8List bytes, String pattern, [int from = 0]) {
  final first = pattern.codeUnitAt(0);
  outer:
  for (var i = from; i <= bytes.length - pattern.length; i++) {
    if (bytes[i] != first) continue;
    for (var k = 1; k < pattern.length; k++) {
      if (bytes[i + k] != pattern.codeUnitAt(k)) continue outer;
    }
    return i;
  }
  return -1;
}

int _lastIndexOf(Uint8List bytes, String pattern, [int? before]) {
  var i = (before ?? bytes.length) - pattern.length;
  outer:
  for (; i >= 0; i--) {
    for (var k = 0; k < pattern.length; k++) {
      if (bytes[i + k] != pattern.codeUnitAt(k)) continue outer;
    }
    return i;
  }
  return -1;
}

// ---------------------------------------------------------------------------
// Stream decoding
// ---------------------------------------------------------------------------

Uint8List decodeStream(PdfStream stream, PdfFile? file, {int maxDecodedBytes = _maxDecodedBytes}) {
  var filters = stream.dict['Filter'];
  var parms = stream.dict['DecodeParms'];
  if (file != null) {
    filters = file.resolve(filters);
    parms = file.resolve(parms);
  }
  final filterList = <String>[];
  if (filters is PdfName) {
    filterList.add(filters.name);
  } else if (filters is PdfArray) {
    for (final f in filters.items) {
      final r = file?.resolve(f) ?? f;
      if (r is PdfName) filterList.add(r.name);
    }
  }
  final parmList = <PdfDict?>[];
  if (parms is PdfDict) {
    parmList.add(parms);
  } else if (parms is PdfArray) {
    for (final p in parms.items) {
      final r = file?.resolve(p) ?? p;
      parmList.add(r is PdfDict ? r : null);
    }
  }
  var data = stream.data;
  for (var i = 0; i < filterList.length; i++) {
    final parm = i < parmList.length ? parmList[i] : null;
    switch (filterList[i]) {
      case 'FlateDecode' || 'Fl':
        data = _inflate(data, maxDecodedBytes.clamp(0, _maxDecodedBytes));
        data = _applyPredictor(data, parm);
      default:
        throw PdfFormatError('Unsupported stream filter ${filterList[i]}');
    }
  }
  return data;
}

const _maxDecodedBytes = 64 * 1024 * 1024;

class _DecodedSink implements Sink<List<int>> {
  _DecodedSink(this.limit);
  final int limit;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (chunk.length > limit - bytes.length) {
      throw _PdfLimitError('Decoded PDF stream exceeds its byte limit');
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}

Uint8List _inflate(Uint8List data, int limit) {
  Uint8List decode(bool raw) {
    final out = _DecodedSink(limit);
    final input = ZLibDecoder(raw: raw).startChunkedConversion(out);
    const chunk = 4096;
    for (var i = 0; i < data.length; i += chunk) {
      input.add(Uint8List.sublistView(data, i, (i + chunk).clamp(i, data.length)));
    }
    input.close();
    return out.bytes.takeBytes();
  }

  try {
    return decode(false);
  } on FormatException {
    try {
      return decode(true);
    } on FormatException catch (e) {
      throw PdfFormatError('Corrupt Flate stream: $e');
    }
  }
}

Uint8List _applyPredictor(Uint8List data, PdfDict? parm) {
  if (parm == null) return data;
  final predictor = (parm['Predictor'] as PdfNum?)?.intValue ?? 1;
  if (predictor < 10) {
    if (predictor == 1) return data;
    throw PdfFormatError('Unsupported predictor $predictor');
  }
  final colors = (parm['Colors'] as PdfNum?)?.intValue ?? 1;
  final bpc = (parm['BitsPerComponent'] as PdfNum?)?.intValue ?? 8;
  final columns = (parm['Columns'] as PdfNum?)?.intValue ?? 1;
  if (colors < 1 || colors > 32 || !const {1, 2, 4, 8, 16}.contains(bpc) ||
      columns < 1 || columns > (_maxDecodedBytes * 8) ~/ (colors * bpc)) {
    throw PdfFormatError('Invalid PDF predictor dimensions');
  }
  final bpp = (colors * bpc + 7) ~/ 8;
  final rowLength = (columns * colors * bpc + 7) ~/ 8;
  if (predictor > 15 || data.isEmpty || data.length > _maxDecodedBytes || data.length % (rowLength + 1) != 0) {
    throw PdfFormatError('Invalid PDF predictor row size');
  }
  final rows = data.length ~/ (rowLength + 1);
  final out = Uint8List(rows * rowLength);
  for (var r = 0; r < rows; r++) {
    final base = r * (rowLength + 1);
    final type = data[base];
    if (type > 4) throw PdfFormatError('Invalid PDF predictor filter');
    final row = Uint8List.sublistView(out, r * rowLength, (r + 1) * rowLength);
    for (var i = 0; i < rowLength; i++) {
      final raw = data[base + 1 + i];
      final left = i >= bpp ? row[i - bpp] : 0;
      final up = r == 0 ? 0 : out[(r - 1) * rowLength + i];
      final upLeft = r == 0 || i < bpp ? 0 : out[(r - 1) * rowLength + i - bpp];
      int v;
      switch (type) {
        case 0:
          v = raw;
        case 1:
          v = raw + left;
        case 2:
          v = raw + up;
        case 3:
          v = raw + ((left + up) >> 1);
        case 4:
          final p = left + up - upLeft;
          final pa = (p - left).abs();
          final pb = (p - up).abs();
          final pc = (p - upLeft).abs();
          final pred = (pa <= pb && pa <= pc) ? left : (pb <= pc ? up : upLeft);
          v = raw + pred;
        default:
          v = raw;
      }
      row[i] = v & 0xFF;
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// File model: cross-reference + object access
// ---------------------------------------------------------------------------

class XrefEntry {
  const XrefEntry.free(this.gen) : type = 0, offset = 0, streamNum = 0, index = 0;
  const XrefEntry.inUse(this.offset, this.gen) : type = 1, streamNum = 0, index = 0;
  const XrefEntry.compressed(this.streamNum, this.index) : type = 2, offset = 0, gen = 0;

  final int type;
  final int offset;
  final int gen;
  final int streamNum;
  final int index;
}

class PdfPageNode {
  PdfPageNode({
    required this.ref,
    required this.dict,
    required this.box,
    required this.rotation,
  });

  final PdfRef ref;
  final PdfDict dict;

  /// Effective visible box (CropBox ∩ MediaBox) in user space: [l, b, r, t].
  final List<double> box;

  /// Display rotation in degrees, one of 0, 90, 180, 270.
  final int rotation;

  double get boxWidth => box[2] - box[0];
  double get boxHeight => box[3] - box[1];
}

class PdfFile {
  PdfFile._(this.bytes);

  /// Parses the cross-reference structure of [bytes].
  factory PdfFile.parse(Uint8List bytes) {
    final file = PdfFile._(bytes);
    file._load();
    return file;
  }

  final Uint8List bytes;
  final Map<int, XrefEntry> _xref = {};
  final Map<int, PdfObj> _cache = {};
  final Set<int> _resolving = {};
  final Map<int, (Uint8List, List<int>, List<int>, int)> _objStreams = {};
  static const _objectStreamBudget = 128 * 1024 * 1024;
  int _objectStreamBytes = 0;
  int _xrefEntriesRead = 0;

  late PdfDict trailer;
  late int startXref;

  /// Whether the newest cross-reference section is a stream (PDF 1.5+).
  bool newestSectionIsStream = false;
  bool _reconstructed = false;
  bool get reconstructed => _reconstructed;

  /// Highest object number + 1 across all sections.
  int get size {
    final declared = (trailer['Size'] as PdfNum?)?.intValue ?? 0;
    return declared > _maxObj ? declared : _maxObj + 1;
  }
  int _maxObj = 0;

  bool get isEncrypted => trailer.containsKey('Encrypt');

  Map<int, XrefEntry> get xrefEntries => Map.unmodifiable(_xref);

  PdfRef? get rootRef {
    final root = trailer['Root'];
    return root is PdfRef ? root : null;
  }

  void _load() {
    final sx = _lastIndexOf(bytes, 'startxref');
    var ok = false;
    if (sx >= 0) {
      final p = PdfParser(bytes, sx + 9);
      final off = int.tryParse(p.readToken());
      if (off != null && off > 0 && off < bytes.length) {
        startXref = off;
        try {
          _readXrefChain(off);
          ok = rootRef != null;
        } on _PdfLimitError {
          rethrow;
        } catch (_) {
          ok = false;
        }
      }
    }
    if (!ok) {
      _reconstruct();
    }
  }

  void _readXrefChain(int offset) {
    final visited = <int>{};
    var first = true;
    int? next = offset;
    while (next != null && !visited.contains(next)) {
      visited.add(next);
      final section = <int, XrefEntry>{};
      final (dict, isStream) = _readXrefSection(next, section);
      if (first) {
        trailer = dict;
        newestSectionIsStream = isStream;
        first = false;
      } else {
        for (final key in ['Root', 'Encrypt', 'Info', 'ID']) {
          final inherited = dict[key];
          if (inherited != null && !trailer.containsKey(key)) trailer[key] = inherited;
        }
      }
      final stm = dict['XRefStm'];
      if (stm is PdfNum && !visited.contains(stm.intValue)) {
        visited.add(stm.intValue);
        final supplement = <int, XrefEntry>{};
        _readXrefSection(stm.intValue, supplement);
        section.addAll(supplement);
      }
      section.forEach((id, entry) => _xref.putIfAbsent(id, () => entry));
      if (_xref.length > 1000000 || visited.length > 4096) {
        throw _PdfLimitError('PDF cross-reference budget exceeded');
      }
      final prev = dict['Prev'];
      next = prev is PdfNum ? prev.intValue : null;
    }
  }

  (PdfDict, bool) _readXrefSection(int offset, Map<int, XrefEntry> section) {
    final p = PdfParser(bytes, offset);
    p.skipWhitespace();
    if (p.readToken(peek: true) == 'xref') {
      p.readToken();
      while (true) {
        final tok = p.readToken(peek: true);
        if (tok == 'trailer') {
          p.readToken();
          final dict = p.parseObject();
          if (dict is! PdfDict) throw PdfFormatError('Bad trailer');
          return (dict, false);
        }
        final start = int.tryParse(p.readToken());
        final count = int.tryParse(p.readToken());
        if (start == null || start < 0 || count == null || count < 0) {
          throw PdfFormatError('Bad xref table');
        }
        _reserveXrefEntries(count);
        for (var i = 0; i < count; i++) {
          final off = int.tryParse(p.readToken());
          final gen = int.tryParse(p.readToken());
          final kind = p.readToken();
          if (off == null || gen == null) throw PdfFormatError('Bad xref entry');
          final num = start + i;
          if (num > _maxObj) _maxObj = num;
          if (kind == 'n' && off > 0) {
            section[num] = XrefEntry.inUse(off, gen);
          } else if (kind == 'f') {
            section[num] = XrefEntry.free(gen);
          } else {
            throw PdfFormatError('Invalid xref entry');
          }
        }
      }
    }
    // Cross-reference stream.
    final (_, _, obj) = p.parseIndirectObject();
    if (obj is! PdfStream) throw PdfFormatError('Expected xref stream');
    final dict = obj.dict;
    final data = decodeStream(obj, null);
    final w = (dict['W'] as PdfArray).items.map((e) => (e as PdfNum).intValue).toList();
    final size = (dict['Size'] as PdfNum).intValue;
    final index = dict['Index'] is PdfArray
        ? (dict['Index'] as PdfArray).items.map((e) => (e as PdfNum).intValue).toList()
        : <int>[0, size];
    if (w.length != 3 || w.any((width) => width < 0 || width > 8) ||
        index.length.isOdd || index.any((value) => value < 0)) {
      throw PdfFormatError('Invalid xref stream layout');
    }
    final entryLen = w[0] + w[1] + w[2];
    if (entryLen == 0) throw PdfFormatError('Empty xref stream entries');
    var cursor = 0;
    int field(int width) {
      var v = 0;
      for (var k = 0; k < width; k++) {
        v = (v << 8) | data[cursor++];
      }
      return v;
    }

    for (var s = 0; s + 1 < index.length; s += 2) {
      final start = index[s];
      final count = index[s + 1];
      if (count > (data.length - cursor) ~/ entryLen) {
        throw PdfFormatError('Invalid xref stream count');
      }
      _reserveXrefEntries(count);
      for (var i = 0; i < count; i++) {
        if (cursor + entryLen > data.length) break;
        final type = w[0] == 0 ? 1 : field(w[0]);
        final f2 = field(w[1]);
        final f3 = field(w[2]);
        final num = start + i;
        if (num > _maxObj) _maxObj = num;
        if (type == 0) {
          section[num] = XrefEntry.free(f3);
        } else if (type == 1 && f2 > 0) {
          section[num] = XrefEntry.inUse(f2, f3);
        } else if (type == 2) {
          section[num] = XrefEntry.compressed(f2, f3);
        }
      }
    }
    return (dict, true);
  }

  void _reserveXrefEntries(int count) {
    if (count > 1000000 - _xrefEntriesRead) throw _PdfLimitError('PDF cross-reference budget exceeded');
    _xrefEntriesRead += count;
  }

  /// Rebuilds the cross-reference by scanning for `n g obj` markers — used for
  /// damaged files whose offsets do not match their content.
  void _reconstruct() {
    _reconstructed = true;
    _xref.clear();
    _cache.clear();
    _objStreams.clear();
    _objectStreamBytes = 0;
    final text = latin1.decode(bytes, allowInvalid: true);
    final re = RegExp(r'(?<![0-9])(\d{1,10})\s+(\d{1,5})\s+obj\b');
    for (final m in re.allMatches(text)) {
      final num = int.parse(m.group(1)!);
      final gen = int.parse(m.group(2)!);
      _xref[num] = XrefEntry.inUse(m.start, gen);
      if (_xref.length > 1000000) throw _PdfLimitError('PDF object count exceeds limit');
      if (num > _maxObj) _maxObj = num;
    }
    // Objects inside object streams.
    for (final entry in _xref.entries.toList()) {
      try {
        final obj = getObject(PdfRef(entry.key, entry.value.gen));
        if (obj is PdfStream && (obj.dict['Type'] as PdfName?)?.name == 'ObjStm') {
          final (_, nums, _, _) = _loadObjStream(entry.key);
          for (var i = 0; i < nums.length; i++) {
            _xref.putIfAbsent(nums[i], () => XrefEntry.compressed(entry.key, i));
            if (nums[i] > _maxObj) _maxObj = nums[i];
          }
        }
      } on _PdfLimitError {
        rethrow;
      } catch (_) {}
    }
    PdfDict? found;
    var idx = _lastIndexOf(bytes, 'trailer');
    while (idx >= 0 && found == null) {
      try {
        final p = PdfParser(bytes, idx + 7);
        final d = p.parseObject();
        if (d is PdfDict && d['Root'] is PdfRef) found = d;
      } catch (_) {}
      idx = _lastIndexOf(bytes, 'trailer', idx);
    }
    if (found == null) {
      for (final entry in _xref.entries) {
        try {
          final obj = getObject(PdfRef(entry.key, entry.value.gen));
          final dict = obj is PdfStream ? obj.dict : obj;
          if (dict is PdfDict && (dict['Type'] as PdfName?)?.name == 'XRef' && dict['Root'] is PdfRef) {
            found = dict;
            break;
          }
          if (dict is PdfDict && (dict['Type'] as PdfName?)?.name == 'Catalog') {
            found = PdfDict({'Root': PdfRef(entry.key, entry.value.gen)});
          }
        } catch (_) {}
      }
    }
    if (found == null) throw PdfFormatError('Could not locate the document catalog');
    trailer = found.copy()..remove('Prev')..remove('XRefStm');
    trailer['Size'] = PdfNum(_maxObj + 1);
    startXref = 0;
    newestSectionIsStream = false;
  }

  /// Resolves references (one level, repeatedly) to a direct object.
  PdfObj? resolve(PdfObj? obj) {
    var o = obj;
    var guard = 0;
    while (o is PdfRef && guard++ < 32) {
      o = getObject(o);
    }
    return o;
  }

  PdfDict? resolveDict(PdfObj? obj) {
    final r = resolve(obj);
    if (r is PdfDict) return r;
    if (r is PdfStream) return r.dict;
    return null;
  }

  PdfObj getObject(PdfRef ref) {
    final entry = _xref[ref.num];
    if (entry == null || entry.type == 0 || entry.gen != ref.gen) return PdfNull.instance;
    final cached = _cache[ref.num];
    if (cached != null) return cached;
    if (_resolving.length >= 64 || !_resolving.add(ref.num)) throw PdfFormatError('Cyclic PDF reference');
    try {
      return _readObject(ref, entry);
    } finally {
      _resolving.remove(ref.num);
    }
  }

  PdfObj _readObject(PdfRef ref, XrefEntry entry) {
    PdfObj obj;
    if (entry.type == 1) {
      final p = PdfParser(bytes, entry.offset)..lengthResolver = _resolveLength;
      try {
        final (n, g, o) = p.parseIndirectObject();
        if (n != ref.num || g != ref.gen) throw PdfFormatError('Object reference mismatch');
        obj = o;
      } on _PdfLimitError {
        rethrow;
      } catch (_) {
        // Offset drifted: look for the marker nearby.
        _reconstructed = true;
        obj = _findObjectNear(ref, entry.offset) ?? PdfNull.instance;
      }
    } else {
      final (data, nums, offsets, first) = _loadObjStream(entry.streamNum);
      var i = entry.index;
      if (i >= nums.length || nums[i] != ref.num) {
        i = nums.indexOf(ref.num);
      }
      if (i < 0) return PdfNull.instance;
      final p = PdfParser(data, first + offsets[i]);
      obj = p.parseObject();
    }
    _cache[ref.num] = obj;
    return obj;
  }

  PdfObj? _findObjectNear(PdfRef ref, int offset) {
    final marker = '${ref.num} ${ref.gen} obj';
    final from = (offset - 4096).clamp(0, bytes.length);
    final idx = _indexOf(bytes, marker, from);
    if (idx < 0 || idx > offset + 4096 || (idx > 0 && !_isWhite(bytes[idx - 1]))) return null;
    final p = PdfParser(bytes, idx)..lengthResolver = _resolveLength;
    final (_, _, o) = p.parseIndirectObject();
    return o;
  }

  int? _resolveLength(PdfRef ref) {
    final o = getObject(ref);
    return o is PdfNum ? o.intValue : null;
  }

  (Uint8List, List<int>, List<int>, int) _loadObjStream(int num) {
    final cached = _objStreams[num];
    if (cached != null) return cached;
    final entry = _xref[num];
    if (entry == null || entry.type != 1) throw PdfFormatError('Missing object stream $num');
    final p = PdfParser(bytes, entry.offset)..lengthResolver = _resolveLength;
    final (id, generation, obj) = p.parseIndirectObject();
    if (id != num || generation != entry.gen) throw PdfFormatError('Object stream reference mismatch');
    if (obj is! PdfStream) throw PdfFormatError('Object stream $num is not a stream');
    final remaining = _objectStreamBudget - _objectStreamBytes;
    final data = decodeStream(obj, this, maxDecodedBytes: remaining);
    if (data.length > remaining) throw _PdfLimitError('PDF object stream cache exceeds its limit');
    final n = (resolve(obj.dict['N']) as PdfNum).intValue;
    final first = (resolve(obj.dict['First']) as PdfNum).intValue;
    if (n < 0 || n > 1000000 || first < 0 || first > data.length || n > first ~/ 3) {
      throw PdfFormatError('Invalid PDF object stream header');
    }
    final hp = PdfParser(data);
    final nums = <int>[];
    final offsets = <int>[];
    for (var i = 0; i < n; i++) {
      nums.add(int.parse(hp.readToken()));
      offsets.add(int.parse(hp.readToken()));
    }
    final result = (data, nums, offsets, first);
    _objStreams[num] = result;
    _objectStreamBytes += data.length;
    return result;
  }

  /// All pages in document order.
  List<PdfPageNode> pages() {
    final root = resolveDict(trailer['Root']);
    final pagesRef = root?['Pages'];
    if (pagesRef == null) throw PdfFormatError('Catalog has no page tree');
    final out = <PdfPageNode>[];
    final visited = <int>{};

    List<double>? boxOf(PdfObj? o) {
      final r = resolve(o);
      if (r is! PdfArray || r.length < 4) return null;
      final v = r.items.map((e) => (resolve(e) as PdfNum?)?.doubleValue ?? 0).toList();
      return [
        v[0] < v[2] ? v[0] : v[2],
        v[1] < v[3] ? v[1] : v[3],
        v[0] < v[2] ? v[2] : v[0],
        v[1] < v[3] ? v[3] : v[1],
      ];
    }

    void walk(PdfObj node, List<double>? media, List<double>? crop, int rotate, int depth) {
      if (depth > 64) throw PdfFormatError('PDF page tree exceeds 64 levels');
      final ref = node is PdfRef ? node : null;
      if (ref != null) {
        if (visited.contains(ref.num)) return;
        visited.add(ref.num);
      }
      final dict = resolveDict(node);
      if (dict == null) return;
      final m = boxOf(dict['MediaBox']) ?? media;
      final c = boxOf(dict['CropBox']) ?? crop;
      final rotObj = resolve(dict['Rotate']);
      final rot = rotObj is PdfNum ? rotObj.intValue : rotate;
      final type = (resolve(dict['Type']) as PdfName?)?.name;
      final kids = resolve(dict['Kids']);
      if (type == 'Pages' || (type == null && kids is PdfArray)) {
        if (kids is PdfArray) {
          for (final k in kids.items) {
            walk(k, m, c, rot, depth + 1);
          }
        }
        return;
      }
      if (ref == null) return;
      final mediaBox = m ?? const [0.0, 0.0, 612.0, 792.0];
      var box = c ?? mediaBox;
      box = [
        box[0] > mediaBox[0] ? box[0] : mediaBox[0],
        box[1] > mediaBox[1] ? box[1] : mediaBox[1],
        box[2] < mediaBox[2] ? box[2] : mediaBox[2],
        box[3] < mediaBox[3] ? box[3] : mediaBox[3],
      ];
      if (box[2] <= box[0] || box[3] <= box[1]) box = mediaBox;
      out.add(PdfPageNode(ref: ref, dict: dict, box: box, rotation: ((rot % 360) + 360) % 360));
    }

    walk(pagesRef, null, null, 0, 0);
    return out;
  }
}

// ---------------------------------------------------------------------------
// Serializer
// ---------------------------------------------------------------------------

String formatPdfNumber(num v) {
  if (v is int) return v.toString();
  if (v.isNaN || v.isInfinite) return '0';
  final r = (v * 1000).roundToDouble() / 1000;
  if (r == r.truncateToDouble()) return r.toInt().toString();
  var s = r.toStringAsFixed(3);
  while (s.endsWith('0')) {
    s = s.substring(0, s.length - 1);
  }
  if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  if (s == '-0') s = '0';
  return s;
}

void writePdfObject(BytesBuilder out, PdfObj obj) {
  switch (obj) {
    case PdfNull():
      out.add(const [0x6E, 0x75, 0x6C, 0x6C]);
    case PdfBool(:final value):
      out.add(latin1.encode(value ? 'true' : 'false'));
    case PdfNum(:final value, :final raw):
      out.add(latin1.encode(raw ?? formatPdfNumber(value)));
    case PdfName(:final name):
      if (name.startsWith('__kw_')) {
        out.add(latin1.encode(name.substring(5)));
        return;
      }
      out.addByte(0x2F);
      for (final c in name.codeUnits) {
        if (c < 0x21 || c > 0x7E || c == 0x23 || _isDelim(c)) {
          out.add(latin1.encode('#${c.toRadixString(16).padLeft(2, '0').toUpperCase()}'));
        } else {
          out.addByte(c);
        }
      }
    case PdfStr(:final bytes):
      out.addByte(0x3C);
      const hex = '0123456789ABCDEF';
      for (final b in bytes) {
        out.addByte(hex.codeUnitAt(b >> 4));
        out.addByte(hex.codeUnitAt(b & 0xF));
      }
      out.addByte(0x3E);
    case PdfArray(:final items):
      out.addByte(0x5B);
      for (var i = 0; i < items.length; i++) {
        if (i > 0) out.addByte(0x20);
        writePdfObject(out, items[i]);
      }
      out.addByte(0x5D);
    case PdfDict(:final entries):
      out.add(const [0x3C, 0x3C]);
      entries.forEach((k, v) {
        writePdfObject(out, PdfName(k));
        out.addByte(0x20);
        writePdfObject(out, v);
        out.addByte(0x0A);
      });
      out.add(const [0x3E, 0x3E]);
    case PdfRef(:final num, :final gen):
      out.add(latin1.encode('$num $gen R'));
    case PdfStream(:final dict, :final data):
      final d = dict.copy()..['Length'] = PdfNum(data.length);
      writePdfObject(out, d);
      out.add(latin1.encode('\nstream\n'));
      out.add(data);
      out.add(latin1.encode('\nendstream'));
  }
}

PdfArray pdfNumbers(Iterable<num> values) => PdfArray(values.map((v) => PdfNum(v) as PdfObj).toList());

PdfName pdfName(String name) => PdfName(name);
