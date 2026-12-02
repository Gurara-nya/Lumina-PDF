import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/annotation.dart';
import '../pdf/pdf_annotations.dart';
import '../pdf/pdf_core.dart';

/// A document prepared for viewing.
class PreparedDocument {
  const PreparedDocument({
    required this.sourcePath,
    required this.renderPath,
    required this.embedded,
    required this.fileSize,
    this.error,
  });

  /// The user's file — the one annotations are written into.
  final String sourcePath;

  /// A private copy the renderer reads (without Lumina's own annotations,
  /// which are drawn live so they stay editable). Keeping the renderer off
  /// the user's file also lets Lumina rewrite that file safely.
  final String renderPath;
  final EmbeddedAnnotations embedded;
  final int fileSize;

  /// Set when the PDF structure could not be read (it still renders).
  final Object? error;

  bool get canWriteAnnotations => error == null && !embedded.encrypted;
}

class SaveOutcome {
  const SaveOutcome({required this.path, required this.hash, required this.bytesWritten});

  final String path;
  final String? hash;
  final int bytesWritten;
}

/// File-level operations: preparing render copies, writing annotations into
/// PDFs (in place or as a copy), exporting Markdown and reverting.
class DocumentFileService {
  /// Characters Windows and Android refuse in file names.
  static final _unsafeFileChars = RegExp(r'[\\/:*?"<>|\x00-\x1F]');

  Directory? _renderDir;

  Future<Directory> _renders() async {
    final existing = _renderDir;
    if (existing != null) return existing;
    final tmp = await getTemporaryDirectory();
    final dir = Directory(p.join(tmp.path, 'lumina_render'));
    if (!await dir.exists()) await dir.create(recursive: true);
    _renderDir = dir;
    return dir;
  }

  /// Removes stale render copies and shared copies (called at start-up).
  Future<void> purgeRenderCache() async {
    try {
      final dir = await _renders();
      await for (final e in dir.list()) {
        if (e is File) {
          try {
            if (DateTime.now().difference(await e.lastModified()) < const Duration(days: 2)) continue;
            await e.delete();
          } catch (_) {}
        }
      }
      final shared = Directory(p.join(dir.parent.path, 'lumina_share'));
      if (await shared.exists()) {
        await for (final e in shared.list()) {
          try {
            if (DateTime.now().difference((await e.stat()).modified) < const Duration(days: 2)) continue;
            await e.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// An annotated copy named [fileName] in a temporary folder, for the share
  /// sheet when the PDF on disk does not carry Lumina's marks (read-only
  /// files, auto-write turned off, marks removed from the file).
  Future<String> shareCopy(
    String sourcePath,
    List<PdfAnnotation> annotations, {
    required String author,
    required String fileName,
    Map<String, String> quotes = const {},
  }) async {
    final bytes = await File(sourcePath).readAsBytes();
    final out = await Isolate.run(() {
      return PdfAnnotationIO.write(
        bytes,
        annotations,
        options: AnnotationWriteOptions(author: author, quoteResolver: (a) => quotes[a.id] ?? ''),
      );
    });
    final tmp = await getTemporaryDirectory();
    final dir = Directory(p.join(tmp.path, 'lumina_share', const Uuid().v4()));
    await dir.create(recursive: true);
    var name = fileName.replaceAll(_unsafeFileChars, '_').trim();
    if (name.isEmpty) name = 'document.pdf';
    if (!name.toLowerCase().endsWith('.pdf')) name = '$name.pdf';
    final file = File(p.join(dir.path, name));
    await file.writeAsBytes(out, flush: true);
    return file.path;
  }

  Future<PreparedDocument> prepare(String sourcePath) async {
    final dir = await _renders();
    final renderPath = p.join(dir.path, '${const Uuid().v4()}.pdf');
    try {
      // Pass paths only. Reading or sending a large Uint8List on the UI isolate
      // competes with the first navigation frames on both desktop and mobile.
      return await Isolate.run(() => _prepareSnapshot(sourcePath, renderPath));
    } catch (_) {
      await discardRenderCopy(renderPath);
      rethrow;
    }
  }

  static PreparedDocument _prepareSnapshot(String sourcePath, String renderPath) {
    final bytes = File(sourcePath).readAsBytesSync();
    var embedded = EmbeddedAnnotations.empty;
    var render = bytes;
    String? error;
    try {
      (embedded, render) = PdfAnnotationIO.prepareForViewing(bytes);
    } catch (e) {
      error = e.toString(); // PDFium may still be able to read the original bytes.
    }
    File(renderPath).writeAsBytesSync(render);
    return PreparedDocument(
      sourcePath: sourcePath,
      renderPath: renderPath,
      embedded: embedded,
      fileSize: bytes.length,
      error: error,
    );
  }

  Future<void> discardRenderCopy(String renderPath) async {
    try {
      final f = File(renderPath);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// Writes [annotations] into the PDF at [path] (incremental update; the
  /// original bytes are preserved and Lumina's earlier revision is replaced).
  Future<SaveOutcome> saveInto(
    String path,
    List<PdfAnnotation> annotations, {
    required String author,
    Map<String, String> quotes = const {},
  }) async {
    final bytes = await File(path).readAsBytes();
    final out = await Isolate.run(() {
      return PdfAnnotationIO.write(
        bytes,
        annotations,
        options: AnnotationWriteOptions(author: author, quoteResolver: (a) => quotes[a.id] ?? ''),
      );
    });
    await _atomicWrite(path, out);
    final hash = await Isolate.run(() => PdfAnnotationIO.scan(out).hash);
    return SaveOutcome(path: path, hash: hash, bytesWritten: out.length);
  }

  /// Builds an annotated copy and lets the user choose where to save it.
  Future<String?> exportCopy(
    String sourcePath,
    List<PdfAnnotation> annotations, {
    required String author,
    required String suggestedName,
    required bool withIndexPages,
    required String documentTitle,
    Map<String, String> quotes = const {},
  }) async {
    final bytes = await File(sourcePath).readAsBytes();
    final out = await Isolate.run(() {
      return PdfAnnotationIO.write(
        bytes,
        annotations,
        options: AnnotationWriteOptions(
          author: author,
          appendIndexPages: withIndexPages,
          documentTitle: documentTitle,
          quoteResolver: (a) => quotes[a.id] ?? '',
        ),
      );
    });
    return saveBytesWithPicker(out, fileName: suggestedName, mimeType: 'application/pdf', dialogTitle: '导出带批注的 PDF');
  }

  /// Removes every annotation Lumina wrote into [path].
  Future<void> revert(String path) async {
    final bytes = await File(path).readAsBytes();
    final out = await Isolate.run(() => PdfAnnotationIO.removeLumina(bytes));
    if (out.length == bytes.length && _same(out, bytes)) return;
    await _atomicWrite(path, out);
  }

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> _atomicWrite(String path, Uint8List bytes) async {
    final tmp = File('$path.lumina-tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    try {
      await tmp.rename(path);
    } on FileSystemException {
      // Some file systems refuse to replace; fall back to an in-place write.
      await File(path).writeAsBytes(bytes, flush: true);
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }

  Future<String?> saveBytesWithPicker(
    Uint8List bytes, {
    required String fileName,
    required String mimeType,
    required String dialogTitle,
  }) async {
    final uri = await FilePicker.saveFile(
      dialogTitle: dialogTitle,
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeType,
    );
    if (uri == null) return null;
    if (uri.scheme == 'file' || uri.scheme.isEmpty) {
      final path = uri.scheme.isEmpty ? uri.toString() : uri.toFilePath();
      final f = File(path);
      if (!await f.exists() || await f.length() == 0) {
        await f.writeAsBytes(bytes, flush: true);
      }
      return f.path;
    }
    return uri.toString();
  }

  /// Whether Lumina may write into [path] (exists, not read-only, PDF parses).
  Future<bool> isWritable(String path) async {
    try {
      final f = File(path);
      if (!await f.exists()) return false;
      final raf = await f.open(mode: FileMode.append);
      await raf.close();
      return true;
    } catch (_) {
      return false;
    }
  }

  static String describeError(Object e) {
    if (e is PdfFormatError) return e.message;
    if (e is FileSystemException) return '文件无法写入（${e.osError?.message ?? e.message}）';
    return e.toString();
  }
}
