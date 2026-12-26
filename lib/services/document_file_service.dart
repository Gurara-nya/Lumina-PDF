import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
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
    this.reconstructed = false,
    this.sourceSignature,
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
  final bool reconstructed;
  final String? sourceSignature;

  bool get canWriteAnnotations => !reconstructed && !embedded.reconstructed && error == null && !embedded.encrypted;
}

class SaveOutcome {
  const SaveOutcome({required this.path, required this.hash, required this.bytesWritten, this.sourceSignature});

  final String path;
  final String? hash;
  final int bytesWritten;
  final String? sourceSignature;
}

class ExternalFileModifiedException implements Exception {
  const ExternalFileModifiedException(this.path);
  final String path;

  @override
  String toString() => '原 PDF 已被外部修改、移动或删除，请重新打开或另存副本：$path';
}

/// File-level operations: preparing render copies, writing annotations into
/// PDFs (in place or as a copy), exporting Markdown and reverting.
class DocumentFileService {
  /// Characters Windows and Android refuse in file names.
  static final _unsafeFileChars = RegExp(r'[\\/:*?"<>|\x00-\x1F]');

  /// Optional platform hook that mirrors in-place PDF saves back to an Android
  /// writable `content://` provider URI (such as PaperBase's `FileProvider`).
  Future<bool> Function(String localPath, String contentUri)? contentUriWriter;
  final Map<String, String> _writableContentUris = {};

  static String _pathKey(String path) {
    final normalized = p.normalize(p.absolute(path));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  /// Associates [localPath] with a writable external `content://` URI so saves
  /// mirror directly back to the caller app without manual re-sharing.
  void registerWritableContentUri(String localPath, String? contentUri) {
    final key = _pathKey(localPath);
    if (contentUri == null || contentUri.isEmpty) {
      _writableContentUris.remove(key);
    } else {
      _writableContentUris[key] = contentUri;
    }
  }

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
    final source = File(sourcePath);
    final stat = source.statSync();
    final copyFirst = stat.size > 16 * 1024 * 1024;
    final renderFile = File(renderPath);
    if (copyFirst) source.copySync(renderPath);
    final bytes = (copyFirst ? renderFile : source).readAsBytesSync();
    final signature = _signature(stat, sha256.convert(bytes));
    var embedded = EmbeddedAnnotations.empty;
    var render = bytes;
    String? error;
    try {
      (embedded, render) = PdfAnnotationIO.prepareForViewing(bytes);
    } catch (e) {
      error = e.toString(); // PDFium may still be able to read the original bytes.
    }
    if (!copyFirst || !identical(bytes, render)) renderFile.writeAsBytesSync(render);
    return PreparedDocument(
      sourcePath: sourcePath,
      renderPath: renderPath,
      embedded: embedded.withSourceSignature(signature),
      reconstructed: embedded.reconstructed,
      sourceSignature: signature,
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
    String? expectedSourceSignature,
  }) async {
    final marks = List<PdfAnnotation>.of(annotations);
    final outcome = await _serialized(path, () => Isolate.run(() => _updateFile(
      path, expectedSourceSignature, marks, author, quotes,
    )));
    await _mirrorToContentUriIfNeeded(path);
    return outcome;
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
  Future<void> revert(String path, {String? expectedSourceSignature}) async {
    await revertWithSignature(path, expectedSourceSignature: expectedSourceSignature);
  }

  Future<String?> revertWithSignature(String path, {String? expectedSourceSignature}) async {
    final outcome = await _serialized(path, () => Isolate.run(() => _updateFile(
      path, expectedSourceSignature, null, '', const {},
    )));
    await _mirrorToContentUriIfNeeded(path);
    return outcome.sourceSignature;
  }

  Future<void> _mirrorToContentUriIfNeeded(String path) async {
    final writer = contentUriWriter;
    final targetUri = _writableContentUris[_pathKey(path)];
    if (writer == null || targetUri == null) return;
    try {
      await writer(path, targetUri);
    } catch (_) {}
  }

  static final _pendingWrites = <String, Future<void>>{};

  Future<SaveOutcome> _serialized(String path, Future<SaveOutcome> Function() task) {
    final normalized = p.normalize(p.absolute(path));
    final key = Platform.isWindows ? normalized.toLowerCase() : normalized;
    final result = (_pendingWrites[key] ?? Future<void>.value()).then((_) => task());
    final tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _pendingWrites[key] = tail;
    tail.then((_) {
      if (identical(_pendingWrites[key], tail)) _pendingWrites.remove(key);
    });
    return result;
  }

  static String _signature(FileStat stat, Digest digest) =>
      '${stat.size}:${stat.modified.microsecondsSinceEpoch}:$digest';

  static Future<SaveOutcome> _updateFile(
    String path, String? expected, List<PdfAnnotation>? marks, String author, Map<String, String> quotes,
  ) async {
    final source = File(path);
    final stat = source.statSync();
    if (expected != null && stat.type != FileSystemEntityType.file) throw ExternalFileModifiedException(path);
    final bytes = source.readAsBytesSync();
    final originalSignature = _signature(stat, sha256.convert(bytes));
    if (expected != null && originalSignature != expected) throw ExternalFileModifiedException(path);
    final result = marks == null
        ? (bytes: PdfAnnotationIO.removeLumina(bytes), hash: null)
        : PdfAnnotationIO.writeWithHash(bytes, marks, options: AnnotationWriteOptions(
            author: author, quoteResolver: (a) => quotes[a.id] ?? '',
          ));
    if (identical(result.bytes, bytes)) {
      return SaveOutcome(path: path, hash: result.hash, bytesWritten: 0, sourceSignature: originalSignature);
    }
    final tmp = File('$path.${const Uuid().v4()}.lumina-tmp');
    tmp.createSync(exclusive: true);
    try {
      tmp.writeAsBytesSync(result.bytes, flush: true);
      final nextSignature = _signature(tmp.statSync(), sha256.convert(result.bytes));
      for (var attempt = 0; ; attempt++) {
        final current = source.statSync();
        if (current.type != FileSystemEntityType.file || current.size != stat.size || current.modified != stat.modified ||
            _signature(current, await sha256.bind(source.openRead()).first) != originalSignature) {
          throw ExternalFileModifiedException(path);
        }
        try {
          tmp.renameSync(path);
          break;
        } on FileSystemException catch (error) {
          final transient = Platform.isWindows && const {5, 32, 33}.contains(error.osError?.errorCode);
          if (!transient || attempt >= 2) rethrow;
          await Future<void>.delayed(Duration(milliseconds: 40 * (attempt + 1)));
        }
      }
      return SaveOutcome(path: path, hash: result.hash, bytesWritten: result.bytes.length, sourceSignature: nextSignature);
    } finally {
      if (tmp.existsSync()) tmp.deleteSync();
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
