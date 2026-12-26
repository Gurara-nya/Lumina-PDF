import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../models/document_session.dart';
import '../models/preferences.dart';
import '../services/document_file_service.dart';
import '../services/external_files.dart' show ExternalOpenRequest;
import '../services/sample_pdf_service.dart';
import '../services/storage_service.dart';
import '../services/thumbnail_service.dart';
import 'translation_controller.dart';

/// Shell destinations.
enum ShellPage { library, annotations, settings }

/// App-wide state: preferences, the library, open documents and navigation.
class AppController extends ChangeNotifier {
  AppController({
    StorageService? storage,
    SamplePdfService? sampleService,
    DocumentFileService? files,
    TranslationController? translation,
  }) : storage = storage ?? StorageService(),
       _sampleService = sampleService ?? SamplePdfService(),
       files = files ?? DocumentFileService(),
       translation = translation ?? TranslationController() {
    thumbnails = ThumbnailService(this.storage);
  }

  final StorageService storage;
  final SamplePdfService _sampleService;
  final DocumentFileService files;
  late final ThumbnailService thumbnails;

  /// Selection translation, shared by every reader.
  final TranslationController translation;
  final _uuid = const Uuid();

  AppPreferences _prefs = const AppPreferences();
  List<RecentDocument> _recents = [];
  final List<OpenDocumentTab> _tabs = [];
  final Map<String,Future<OpenDocumentTab>> _opening = {};
  String? _activeTabId;
  ShellPage _page = ShellPage.library;
  bool _initialized = false;
  Map<String, int> _activity = {};
  Timer? _activitySave;

  /// Reading position and counts change with every page turned; the library
  /// file is written once they settle (and before the app hides or exits).
  Timer? _recentsSave;

  /// Where the last "open" gesture started (for the container transition).
  final ValueNotifier<Rect?> launchOrigin = ValueNotifier<Rect?>(null);

  /// An Android predictive-back gesture that is closing the active reader.
  final ReaderBackGesture readerBack = ReaderBackGesture();

  /// Readers register a callback that writes pending annotations to the PDF.
  final Map<String, Future<void> Function()> _flushers = {};

  final _liveBundles = <String, DocumentAnnotationBundle Function()>{};

  /// Annotations a reader should reveal once it is ready, by tab id.
  final Map<String, String> _focus = {};

  /// External deep-link jump (page, quote search, and incoming PaperBase marks)
  /// requested for a tab, handed out once when its reader is ready.
  final Map<String, ({int? page, String? quote, List<Map<String, dynamic>> marks})> _externalJumps = {};

  final _settings = _Signal(), _workspace = _Signal(), _library = _Signal(), _shelf = _Signal();

  /// Preferences and start-up. The app's theme listens to this alone, so
  /// reading progress or a new annotation never rebuilds the whole app.
  Listenable get settings => _settings;

  /// The shell page, the open tabs and which one is active.
  Listenable get workspace => _workspace;

  /// Recent documents and their reading statistics.
  Listenable get library => _library;

  /// [library] for the shell pages behind the reader: silent while a reader
  /// covers them (each page turn and new mark would otherwise rebuild the
  /// whole bookshelf off screen). Leaving the reader fires [workspace], which
  /// brings them up to date.
  Listenable get shelf => _shelf;

  /// Notifies the listeners of the changed parts, then those of the whole
  /// controller.
  void _notify({bool settings = false, bool workspace = false, bool library = false}) {
    if (settings) _settings.fire();
    if (workspace) _workspace.fire();
    if (library) {
      _library.fire();
      if (activeTabId == null) _shelf.fire();
    }
    notifyListeners();
  }

  /// For subclasses that change state themselves (such as test doubles).
  @protected
  void notifyChanged({bool settings = false, bool workspace = false, bool library = false}) =>
      _notify(settings: settings, workspace: workspace, library: library);

  AppPreferences get prefs => _prefs;
  List<RecentDocument> get recentDocuments => List.unmodifiable(_recents);
  List<OpenDocumentTab> get openTabs => List.unmodifiable(_tabs);
  String? get activeTabId => _activeTabId;
  ShellPage get page => _page;
  bool get initialized => _initialized;

  OpenDocumentTab? get activeTab {
    for (final t in _tabs) {
      if (t.id == _activeTabId) return t;
    }
    return null;
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _prefs = await storage.loadPreferences();
    _recents = await storage.loadRecentDocuments();
    _activity = await storage.loadActivity();
    await translation.load();
    unawaited(files.purgeRenderCache());
    try {
      final sample = await _sampleService.ensureSamplePdf();
      // Drop guides generated by earlier versions.
      _recents.removeWhere((d) => d.isSample && !_same(d.path, sample.path));
      final has = _recents.any((d) => _same(d.path, sample.path));
      if (!has) {
        _recents.add(
          RecentDocument(
            path: sample.path,
            title: SamplePdfService.displayTitle,
            lastOpenedAt: DateTime.now().subtract(const Duration(minutes: 1)),
            pageCount: SamplePdfService.pageCount,
            fileSizeBytes: (await sample.stat()).size,
            isSample: true,
          ),
        );
        _sortRecents();
        await storage.saveRecentDocuments(_recents);
      }
    } catch (_) {}
    _initialized = true;
    _notify(settings: true, workspace: true, library: true);
  }

  static bool _same(String a, String b) => p.equals(a,b);

  // ---------------------------------------------------------------- prefs

  Future<void> updatePrefs(AppPreferences Function(AppPreferences p) update) async {
    final next = update(_prefs);
    _prefs = next;
    _notify(settings: true);
    await storage.savePreferences(next);
  }

  // ------------------------------------------------------------ navigation

  void showPage(ShellPage page) {
    if (_page == page && _activeTabId == null) return;
    _page = page;
    _activeTabId = null;
    _notify(workspace: true);
  }

  void showLibrary() => showPage(ShellPage.library);

  /// Leaves the reader for the shell page it was opened from (the library,
  /// or the annotations list scrolled where the user left it).
  void leaveReader() {
    if (_activeTabId == null) return;
    _activeTabId = null;
    _notify(workspace: true);
  }

  void switchTab(String id) {
    if (_activeTabId == id) return;
    _activeTabId = id;
    _notify(workspace: true);
  }

  /// The annotation the reader of [tabId] should reveal, handed out once.
  String? takeFocus(String tabId) => _focus.remove(tabId);

  /// External page/quote/marks jump requested for [tabId], handed out once.
  ({int? page, String? quote, List<Map<String, dynamic>> marks})? takeExternalJump(String tabId) =>
      _externalJumps.remove(tabId);

  void closeTab(String id) {
    final idx = _tabs.indexWhere((t) => t.id == id);
    if (idx < 0) return;
    final tab = _tabs.removeAt(idx);
    _flushers.remove(id);
    _liveBundles.remove(id);
    _focus.remove(id);
    _externalJumps.remove(id);
    if (_activeTabId == id) {
      _activeTabId = _tabs.isEmpty ? null : _tabs[idx.clamp(0, _tabs.length - 1)].id;
    }
    _notify(workspace: true);
    final render = tab.renderPath;
    if (render != null) {
      Future<void>.delayed(const Duration(seconds: 4), () => files.discardRenderCopy(render));
    }
  }

  void cycleTab(int delta) {
    if (_tabs.isEmpty) return;
    final idx = _tabs.indexWhere((t) => t.id == _activeTabId);
    final next = ((idx < 0 ? 0 : idx) + delta) % _tabs.length;
    _activeTabId = _tabs[next < 0 ? next + _tabs.length : next].id;
    _notify(workspace: true);
  }

  // ------------------------------------------------------------- opening

  Future<OpenDocumentTab?> pickAndOpenPdf({Rect? origin}) async {
    final picked = await FilePicker.pickFile(
      dialogTitle: '选择要阅读与批注的 PDF',
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );
    final path = picked?.path;
    if (picked == null || path == null || path.isEmpty) return null;
    final document = Platform.isAndroid ? await importPickedPdf(path) : path;
    return openDocument(document, customTitle: picked.name, origin: origin);
  }

  /// Imports a picker's temporary file under a stable identity derived from its
  /// original bytes. Reopening the same content keeps edits in its managed copy.
  Future<String> importPickedPdf(String path) async {
    final dir = await storage.subDir('imported_pdfs');
    final temp = File(p.join(dir.path, '${_uuid.v4()}.tmp'));
    try {
      await File(path).openRead().pipe(temp.openWrite());
      final hash = await sha256.bind(temp.openRead()).first;
      final dest = File(p.join(dir.path, '$hash.pdf'));
      // Concurrent imports are serialized at publication. A second import
      // must never replace a file that may already have local annotations.
      return await _publishImport(temp, dest);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> _importQueue = Future.value();

  Future<String> _publishImport(File temp, File dest) {
    final published = _importQueue.then((_) async {
      if (!await dest.exists()) await temp.rename(dest.path);
      return dest.path;
    });
    _importQueue = published.then<void>((_) {}, onError: (Object _) {});
    return published;
  }

  Future<OpenDocumentTab> openSamplePdf({Rect? origin}) async {
    final sample = await _sampleService.ensureSamplePdf();
    return openDocument(sample.path, customTitle: SamplePdfService.displayTitle, isSample: true, origin: origin);
  }

  /// Opens (or switches to) a document. With [focusAnnotation], a new reader
  /// starts on [focusPage], and the reader reveals that annotation once ready.
  /// With [focusQuote] or [paperbaseMarks], the reader highlights the requested
  /// passage and materializes incoming PaperBase highlights.
  Future<OpenDocumentTab> openDocument(
    String filePath, {
    String? customTitle,
    bool isSample = false,
    Rect? origin,
    String? focusAnnotation,
    int? focusPage,
    String? focusQuote,
    List<Map<String, dynamic>> paperbaseMarks = const [],
    bool reloadIfOpen = false,
  }) async {
    final normalized = p.normalize(filePath);
    final hasExtJump =
        focusPage != null ||
        (focusQuote != null && focusQuote.trim().isNotEmpty) ||
        paperbaseMarks.isNotEmpty;
    for (var idx = 0; idx < _tabs.length; idx++) {
      final tab = _tabs[idx];
      if (_same(tab.path, normalized)) {
        launchOrigin.value = origin;
        if (focusAnnotation != null) _focus[tab.id] = focusAnnotation;
        if (hasExtJump) {
          _externalJumps[tab.id] = (
            page: focusPage,
            quote: focusQuote,
            marks: paperbaseMarks,
          );
        }
        if (reloadIfOpen && tab.status == TabStatus.ready) {
          final oldRender = tab.renderPath;
          try {
            final prepared = await files.prepare(tab.path);
            final saved = await storage.loadBundle(tab.path);
            final writable =
                prepared.canWriteAnnotations && await files.isWritable(tab.path);
            _tabs[idx] = tab.copyWith(
              renderPath: prepared.renderPath,
              sourceSignature: prepared.sourceSignature,
              embedded: prepared.embedded,
              initialBundle: saved,
              initialPage: focusPage ?? tab.initialPage,
              canWrite: writable,
            );
            if (oldRender != null && oldRender != prepared.renderPath) {
              Future<void>.delayed(
                const Duration(seconds: 4),
                () => files.discardRenderCopy(oldRender),
              );
            }
          } catch (_) {}
        }
        if (_activeTabId == tab.id) {
          _notify(workspace: true);
        } else {
          switchTab(tab.id);
        }
        return _opening[tab.id] ?? Future.value(_tabs[idx]);
      }
    }
    final previous = _recents.where((d) => _same(d.path, normalized)).firstOrNull;
    final tab = OpenDocumentTab(
      id: _uuid.v4(),
      path: normalized,
      title: customTitle ?? previous?.title ?? p.basename(normalized),
      initialPage: focusPage ?? previous?.lastPage ?? 1,
    );
    launchOrigin.value = origin;
    _tabs.add(tab);
    _activeTabId = tab.id;
    if (focusAnnotation != null) _focus[tab.id] = focusAnnotation;
    if (hasExtJump) {
      _externalJumps[tab.id] = (
        page: focusPage,
        quote: focusQuote,
        marks: paperbaseMarks,
      );
    }
    final future = _prepareTab(tab, previous, isSample, DateTime.now(), startPage: focusPage);
    _opening[tab.id] = future;
    _notify(workspace: true);
    try {
      return await future;
    } finally {
      _opening.remove(tab.id);
    }
  }

  Future<OpenDocumentTab> _prepareTab(
    OpenDocumentTab tab,
    RecentDocument? previous,
    bool isSample,
    DateTime openedAt, {
    int? startPage,
  }) async {
    late final FileStat stat;
    try {
      stat = await File(tab.path).stat();
      if (stat.type != FileSystemEntityType.file) throw FileSystemException('文件不存在或已被移动', tab.path);
    } catch (_) {
      closeTab(tab.id);
      rethrow;
    }
    PreparedDocument? snapshot;
    var result = tab;
    try {
      // Register the tab before I/O, then overlap the sidecar read with the PDF scan.
      final tasks = (
        files.prepare(tab.path).then((prepared) {
          snapshot = prepared;
          return prepared;
        }),
        storage.loadBundle(tab.path),
      );
      late PreparedDocument prepared;
      late DocumentAnnotationBundle saved;
      try {
        (prepared, saved) = await tasks.wait;
      } on ParallelWaitError<(PreparedDocument?, DocumentAnnotationBundle?), (AsyncError?, AsyncError?)> catch (e) {
        final failure = e.errors.$1 ?? e.errors.$2!;
        Error.throwWithStackTrace(failure.error, failure.stackTrace);
      }
      final writable = prepared.canWriteAnnotations && await files.isWritable(tab.path);
      result = tab.copyWith(
        renderPath: prepared.renderPath,
        sourceSignature: prepared.sourceSignature,
        embedded: prepared.embedded,
        initialBundle: saved,
        initialPage: startPage ?? saved.lastPage,
        status: TabStatus.ready,
        canWrite: writable,
      );
      if (_tabs.any((t) => t.id == tab.id)) {
        final existing = _recents.indexWhere((d) => _same(d.path, tab.path));
        final old = existing < 0 ? previous : _recents.removeAt(existing);
        final entry =
            old?.copyWith(lastOpenedAt: openedAt, fileSizeBytes: prepared.fileSize, annotationCount: saved.annotations.length) ??
            RecentDocument(
              path: tab.path,
              title: tab.title,
              lastOpenedAt: openedAt,
              lastPage: saved.lastPage,
              annotationCount: saved.annotations.length,
              fileSizeBytes: prepared.fileSize,
              isSample: isSample,
            );
        _recents.insert(0, entry);
        _sortRecents();
        unawaited(_saveRecents());
      }
    } catch (e) {
      result = tab.copyWith(status: TabStatus.failed, error: DocumentFileService.describeError(e));
    }
    final index = _tabs.indexWhere((t) => t.id == tab.id);
    if (snapshot != null && (index < 0 || result.status != TabStatus.ready)) {
      await files.discardRenderCopy(snapshot!.renderPath);
    }
    if (index >= 0) {
      result = result.copyWith(title: _tabs[index].title);
      _tabs[index] = result;
      _notify(workspace: true, library: true);
    }
    return result;
  }

  /// Opens a document passed on the command line or from another app.
  Future<void> openExternal(String path) async {
    if (!path.toLowerCase().endsWith('.pdf')) return;
    try {
      await openDocument(path);
    } catch (_) {}
  }

  Future<List<OpenDocumentTab>> openExternalPaths(List<String> paths) =>
      openExternalRequests([
        for (final path in paths) ExternalOpenRequest(path: path),
      ]);

  Future<List<OpenDocumentTab>> openExternalRequests(
    List<ExternalOpenRequest> requests,
  ) async {
    final seen = <String>{};
    final opened = <OpenDocumentTab>[];
    for (final req in requests) {
      if (p.extension(req.path).toLowerCase() != '.pdf') continue;
      final normalized = p.normalize(p.absolute(req.path));
      if (!seen.add(p.canonicalize(normalized))) continue;
      if (req.migratedFrom != null && req.migratedFrom!.isNotEmpty) {
        await relocateRecent(req.migratedFrom!, normalized);
      }
      if (req.writableUri != null && req.writableUri!.isNotEmpty) {
        files.registerWritableContentUri(normalized, req.writableUri);
      }
      try {
        opened.add(
          await openDocument(
            normalized,
            focusPage: req.page,
            focusQuote: req.quote,
            paperbaseMarks: req.paperbaseMarks,
            reloadIfOpen: req.reloadIfOpen,
          ),
        );
      } on FileSystemException {
        // A missing item must not prevent the remaining documents opening.
      }
    }
    return opened;
  }

  // --------------------------------------------------------------- library

  Future<void> updateDocumentStats({
    required String filePath,
    int? lastPage,
    int? pageCount,
    int? annotationCount,
  }) async {
    final idx = _recents.indexWhere((d) => _same(d.path, filePath));
    if (idx < 0) return;
    final cur = _recents[idx];
    final next = cur.copyWith(
      lastPage: lastPage ?? cur.lastPage,
      pageCount: pageCount ?? cur.pageCount,
      annotationCount: annotationCount ?? cur.annotationCount,
      lastOpenedAt: DateTime.now(),
    );
    if (next.lastPage == cur.lastPage && next.pageCount == cur.pageCount && next.annotationCount == cur.annotationCount) {
      return;
    }
    _recents[idx] = next;
    _notify(library: true);
    _recentsSave?.cancel();
    _recentsSave = Timer(const Duration(seconds: 3), () => unawaited(_saveRecents()));
  }

  /// Saves the library list; a failed write leaves the previous file and is
  /// retried with the next change (or on exit).
  Future<void> _saveRecents() async {
    _recentsSave?.cancel();
    try {
      await storage.saveRecentDocuments(_recents);
    } catch (_) {}
  }

  Future<void> togglePinRecent(String filePath) async {
    final idx = _recents.indexWhere((d) => _same(d.path, filePath));
    if (idx < 0) return;
    _recents[idx] = _recents[idx].copyWith(pinned: !_recents[idx].pinned);
    _sortRecents();
    _notify(library: true);
    await storage.saveRecentDocuments(_recents);
  }

  Future<void> renameRecent(String filePath, String title) async {
    final idx = _recents.indexWhere((d) => _same(d.path, filePath));
    if (idx < 0 || title.trim().isEmpty) return;
    final name = title.trim();
    _recents[idx] = _recents[idx].copyWith(title: name);
    final tab = _tabs.indexWhere((t) => _same(t.path, filePath));
    if (tab >= 0) _tabs[tab] = _tabs[tab].copyWith(title: name);
    _notify(library: true, workspace: tab >= 0);
    await storage.saveRecentDocuments(_recents);
  }

  final _relocating = <String>{};

  Future<bool> relocateRecent(String oldPath, String newPath) async {
    final destination = p.normalize(newPath);
    final paths = {p.canonicalize(oldPath), p.canonicalize(destination)};
    if (_relocating.any(paths.contains)) return false;
    _relocating.addAll(paths);
    try {
      final stat = await File(destination).stat();
      if (stat.type != FileSystemEntityType.file) return false;
      final same = _same(oldPath, destination);
      bool conflicts() => !same && (_recents.any((d) => _same(d.path, destination)) ||
          _tabs.any((t) => _same(t.path, destination)));
      if (conflicts() || !_recents.any((d) => _same(d.path, oldPath))) return false;
      final reader = _tabs.where((t) => _same(t.path, oldPath)).firstOrNull;
      if (!same && reader != null) {
        final live = liveBundleFor(oldPath);
        if (live != null) {
          await storage.saveBundle(oldPath, live);
        } else {
          await _flushers[reader.id]?.call();
        }
      }
      if (!await storage.migrateBundle(oldPath, destination) || conflicts()) return false;

      final index = _recents.indexWhere((d) => _same(d.path, oldPath));
      if (index < 0) return false;
      final previous = _recents[index];
      final relocated = previous.copyWith(path: destination, fileSizeBytes: stat.size);
      _recents[index] = relocated;
      try {
        await storage.saveRecentDocuments(_recents);
      } catch (_) {
        final current = _recents.indexWhere((d) => _same(d.path, destination));
        if (current >= 0) {
          _recents[current] = _recents[current].copyWith(path: previous.path, fileSizeBytes: previous.fileSizeBytes);
        }
        rethrow;
      }
      final oldTab = _tabs.where((tab) => _same(tab.path, oldPath)).firstOrNull;
      if (!same && oldTab != null) {
        await _reopenRelocated(oldTab, relocated);
      } else {
        _notify(library: true);
      }
      try {
        await thumbnails.clearForPath(oldPath);
      } on FileSystemException {
        // A locked old cover is expendable. The document has already moved.
      }
      return true;
    } finally {
      _relocating.removeAll(paths);
    }
  }

  Future<void> _reopenRelocated(OpenDocumentTab old, RecentDocument recent) async {
    // Reader controllers bind to a path for their lifetime. A new ID also
    // keeps the old widget's delayed unregister/dispose off the new reader.
    final live = liveBundleFor(old.path);
    final replacement = OpenDocumentTab(id: _uuid.v4(), path: recent.path, title: old.title,
        initialPage: live?.lastPage ?? recent.lastPage);
    final index = _tabs.indexOf(old);
    _tabs[index] = replacement;
    if (_activeTabId == old.id) _activeTabId = replacement.id;
    _flushers.remove(old.id);
    _liveBundles.remove(old.id);
    _focus.remove(old.id);
    final render = old.renderPath;
    if (render != null) {
      Future<void>.delayed(const Duration(seconds: 4), () => files.discardRenderCopy(render));
    }
    final prepared = () async {
      if (live != null) await storage.saveBundle(recent.path, live);
      return _prepareTab(replacement, recent, recent.isSample, recent.lastOpenedAt);
    }();
    _opening[replacement.id] = prepared;
    _notify(library: true, workspace: true);
    try {
      await prepared;
    } catch (e) {
      final at = _tabs.indexWhere((t) => t.id == replacement.id);
      if (at >= 0) {
        _tabs[at] = replacement.copyWith(status: TabStatus.failed, error: e.toString());
        _notify(workspace: true);
      }
      rethrow;
    } finally {
      _opening.remove(replacement.id);
    }
  }

  Future<RecentDocument?> removeRecent(String filePath) async {
    final idx = _recents.indexWhere((d) => _same(d.path, filePath));
    if (idx < 0) return null;
    final removed = _recents.removeAt(idx);
    _notify(library: true);
    await storage.saveRecentDocuments(_recents);
    return removed;
  }

  Future<void> restoreRecent(RecentDocument doc) async {
    if (_recents.any((d) => _same(d.path, doc.path))) return;
    _recents.add(doc);
    _sortRecents();
    _notify(library: true);
    await storage.saveRecentDocuments(_recents);
  }

  void _sortRecents() {
    _recents.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.lastOpenedAt.compareTo(a.lastOpenedAt);
    });
  }

  List<RecentDocument> libraryView({String query = '', LibraryFilter filter = LibraryFilter.all}) {
    final q = query.trim().toLowerCase();
    final list = _recents.where((d) {
      if (q.isNotEmpty && !d.title.toLowerCase().contains(q)) return false;
      return switch (filter) {
        LibraryFilter.all => true,
        LibraryFilter.pinned => d.pinned,
        LibraryFilter.annotated => d.annotationCount > 0,
        LibraryFilter.reading => d.pageCount > 0 && !d.finished && d.lastPage > 1,
      };
    }).toList();
    if (_prefs.librarySort != LibrarySort.recent) {
      list.sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        final order = _prefs.librarySort == LibrarySort.name
            ? a.title.toLowerCase().compareTo(b.title.toLowerCase())
            : b.progress.compareTo(a.progress);
        return order != 0 ? order : b.lastOpenedAt.compareTo(a.lastOpenedAt);
      });
    }
    return list;
  }

  /// Whether [revealInFolder] can show files here. Android keeps opened PDFs
  /// as private copies that no file manager can browse to.
  static bool get canRevealFiles => Platform.isWindows || Platform.isMacOS;

  /// Opens File Explorer / Finder at [path] with the file selected, or at its
  /// folder when the file is gone. False when neither exists.
  Future<bool> revealInFolder(String path) async {
    if (!canRevealFiles) return false;
    final file = p.normalize(path);
    if (Platform.isMacOS) {
      if (await File(file).exists()) {
        final res = await Process.run('/usr/bin/open', ['-R', file]);
        return res.exitCode == 0;
      }
      final folder = p.dirname(file);
      if (!await Directory(folder).exists()) return false;
      final res = await Process.run('/usr/bin/open', [folder]);
      return res.exitCode == 0;
    }
    // Explorer splits `/select,<path>` at commas, so such paths open the folder.
    if (!file.contains(',') && await File(file).exists()) {
      await Process.run('explorer.exe', ['/select,', file]);
      return true;
    }
    final folder = p.dirname(file);
    if (!await Directory(folder).exists()) return false;
    return launchUrl(Uri.directory(folder, windows: true));
  }

  /// The file to give the share sheet for the document at [path]: the PDF
  /// itself once Lumina's marks are written into it, otherwise an annotated
  /// copy. An open reader writes its pending marks first.
  Future<String> shareablePdf(String path, {required String title}) async =>
      (await prepareShareablePdf(path, title: title)).path;

  Future<({String path, bool usedFallback, String? error})> prepareShareablePdf(
    String path, {required String title}
  ) async {
    try {
      final tab = _tabs.where((t) => _same(t.path, path)).firstOrNull;
      if (tab != null) await _flushers[tab.id]?.call();
      final bundle = liveBundleFor(path) ?? await storage.loadBundleOrNull(path);
      if (bundle == null || (!bundle.pdfDirty && !bundle.detached)) {
        return (path: path, usedFallback: false, error: null);
      }
      final name = title.toLowerCase().endsWith('.pdf') ? title : '$title.pdf';
      final copy = await files.shareCopy(path, bundle.annotations, author: _prefs.effectiveAuthor, fileName: name);
      return (path: copy, usedFallback: false, error: null);
    } catch (e) {
      return (path: path, usedFallback: true, error: e.toString());
    }
  }

  void registerLiveBundle(String tabId, DocumentAnnotationBundle Function() getter) => _liveBundles[tabId] = getter;

  void unregisterLiveBundle(String tabId) => _liveBundles.remove(tabId);

  DocumentAnnotationBundle? liveBundleFor(String path) {
    final tab = _tabs.where((t) => _same(t.path, path)).firstOrNull;
    return tab == null ? null : _liveBundles[tab.id]?.call();
  }

  // -------------------------------------------------------------- activity

  static String _dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  void recordPageTurn() {
    final key = _dayKey(DateTime.now());
    _activity[key] = (_activity[key] ?? 0) + 1;
    _activitySave?.cancel();
    _activitySave = Timer(const Duration(seconds: 3), () => storage.saveActivity(_activity));
  }

  /// Pages turned on each of the last [days] days (oldest first).
  List<int> recentActivity({int days = 7}) {
    final now = DateTime.now();
    return [
      for (var i = days - 1; i >= 0; i--) _activity[_dayKey(now.subtract(Duration(days: i)))] ?? 0,
    ];
  }

  int get pagesToday => _activity[_dayKey(DateTime.now())] ?? 0;

  // ----------------------------------------------------------------- saving

  void registerFlusher(String tabId, Future<void> Function() flush) => _flushers[tabId] = flush;

  void unregisterFlusher(String tabId) => _flushers.remove(tabId);

  /// Saves everything still pending: each open reader's marks, bookmarks and
  /// position (and the PDF itself when auto-write is on), the library and the
  /// reading activity. Runs before the app exits or goes to the background.
  Future<void> flushAll() async {
    for (final f in _flushers.values.toList()) {
      try {
        await f();
      } catch (_) {}
    }
    _activitySave?.cancel();
    _recentsSave?.cancel();
    await Future.wait([
      storage.saveActivity(_activity).catchError((Object _) {}),
      storage.saveRecentDocuments(_recents).catchError((Object _) {}),
    ]);
  }

  @override
  void dispose() {
    _activitySave?.cancel();
    _recentsSave?.cancel();
    translation.dispose();
    launchOrigin.dispose();
    readerBack.dispose();
    _settings.dispose();
    _workspace.dispose();
    _library.dispose();
    _shelf.dispose();
    super.dispose();
  }
}

/// A listenable fired by its owner for one kind of change.
class _Signal extends ChangeNotifier {
  void fire() => notifyListeners();
}

/// Progress of a system back gesture that will close the reader, so the
/// workspace can shrink the reader under the finger (Android predictive back).
class ReaderBackGesture extends ChangeNotifier {
  double _progress = 0;

  /// -1 when the swipe started at the left edge, 1 at the right edge.
  double edge = 1;
  bool active = false;
  bool committed = false;

  double get progress => _progress;

  set progress(double value) {
    _progress = value.clamp(0.0, 1.0);
    notifyListeners();
  }

  void begin(double fromEdge) {
    edge = fromEdge;
    active = true;
    committed = false;
    _progress = 0;
    notifyListeners();
  }

  void commit() {
    active = false;
    committed = true;
    notifyListeners();
  }

  void cancel() {
    active = false;
    committed = false;
    notifyListeners();
  }
}
