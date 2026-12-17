import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../models/annotation.dart';
import '../models/document_session.dart';
import '../models/preferences.dart';
import '../pdf/pdf_annotations.dart';
import '../services/document_file_service.dart';
import '../services/storage_service.dart';

/// Side panel tabs.
enum ReaderPanel {
  pages('页面', Icons.grid_view_rounded),
  outline('目录', Icons.toc_rounded),
  annotations('批注', Icons.edit_note_rounded),
  bookmarks('书签', Icons.bookmarks_outlined),
  search('搜索', Icons.search_rounded);

  const ReaderPanel(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// Whether the PDF file reflects Lumina's annotations.
enum PdfSyncState {
  synced('已写入 PDF', Icons.cloud_done_outlined),
  pending('有改动未写入', Icons.edit_outlined),
  saving('正在写入 PDF…', Icons.sync_rounded),
  failed('写入失败', Icons.error_outline_rounded),
  readOnly('文件只读', Icons.lock_outline_rounded),
  detached('仅保存在 Lumina', Icons.link_off_rounded),
  empty('暂无批注', Icons.edit_note_rounded);

  const PdfSyncState(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// Per-document reader state: annotations with undo/redo, tools and their
/// remembered styles, bookmarks, view preferences, and syncing to the PDF.
class ReaderController extends ChangeNotifier {
  ReaderController({
    required this.filePath,
    required this.title,
    required this.storage,
    required this.files,
    required this.canWrite,
    this.sourceSignature,
    required this._author,
    ReadingColorMode initialColorMode = ReadingColorMode.original,
    PdfViewLayoutMode initialLayout = PdfViewLayoutMode.continuous,
    this.onStatsChanged,
  }) : _readingColorMode = initialColorMode,
       _layoutMode = initialLayout;

  final String filePath;
  final String title;
  final StorageService storage;
  final DocumentFileService files;
  bool canWrite;
  String? sourceSignature;
  final void Function({int? lastPage, int? pageCount, int? annotationCount})? onStatsChanged;

  final _uuid = const Uuid();
  Timer? _sidecarDebounce;
  String _author;
  bool _disposed = false;

  // View
  int _currentPage = 1;
  int _pageCount = 0;
  double _zoom = 1.0;
  PdfViewLayoutMode _layoutMode;
  ReadingColorMode _readingColorMode;
  bool _hudVisible = true;
  bool _panelOpen = false;
  ReaderPanel _panel = ReaderPanel.pages;
  bool _searchActive = false;

  // Data
  List<PdfAnnotation> _annotations = const [];
  Map<int, List<PdfAnnotation>> _byPage = {};
  int _mutationVersion = 0;
  int _txVersion = 0;
  int get mutationVersion => _mutationVersion;

  void _replaceAnnotations(List<PdfAnnotation> next, {bool edit = true}) {
    _annotations = List.unmodifiable(next);
    final groups = <int, List<PdfAnnotation>>{};
    for (final annotation in next) {
      (groups[annotation.pageNumber] ??= []).add(annotation);
    }
    _byPage = {for (final entry in groups.entries) entry.key: List.unmodifiable(entry.value)};
    if (edit) {
      _mutationVersion++;
      _pdfDirty = true;
    }
  }
  List<ForeignAnnotation> _foreign = [];
  List<DocumentBookmark> _bookmarks = [];
  final List<List<PdfAnnotation>> _undo = [];
  final List<List<PdfAnnotation>> _redo = [];
  static const _maxHistory = 80;
  List<PdfAnnotation>? _txSnapshot;
  bool _loaded = false;

  // PDF sync
  String? _embeddedHash;
  bool _pdfDirty = false;
  bool _detached = false;
  bool _saving = false;
  String? _lastError;
  DateTime? _lastSavedAt;
  Future<bool>? _saveInFlight;

  // Tools
  AnnotationTool _tool = AnnotationTool.browse;
  AnnotationTool _lastMarkup = AnnotationTool.highlight;
  AnnotationTool _lastInk = AnnotationTool.pen;
  AnnotationShapeKind _shapeKind = AnnotationShapeKind.rectangle;
  bool _shapeFilled = false;
  double _textFontSize = 14;
  bool _stylusOnly = false;
  String? _selectedId;

  final Map<AnnotationTool, Color> _colors = {
    AnnotationTool.highlight: const Color(0xFFFFD43B),
    AnnotationTool.underline: const Color(0xFFEF4444),
    AnnotationTool.strikethrough: const Color(0xFFFB7185),
    AnnotationTool.pen: const Color(0xFF2563EB),
    AnnotationTool.marker: const Color(0xFF4ADE80),
    AnnotationTool.shape: const Color(0xFFEF4444),
    AnnotationTool.stickyNote: const Color(0xFFFFD43B),
    AnnotationTool.textBox: const Color(0xFF1E293B),
  };
  final Map<AnnotationTool, double> _widths = {
    AnnotationTool.pen: 2.6,
    AnnotationTool.marker: 14.0,
    AnnotationTool.shape: 2.6,
  };
  final Map<AnnotationTool, double> _opacities = {
    AnnotationTool.highlight: 0.5,
    AnnotationTool.underline: 0.92,
    AnnotationTool.strikethrough: 0.92,
    AnnotationTool.pen: 1.0,
    AnnotationTool.marker: 0.36,
    AnnotationTool.shape: 0.95,
    AnnotationTool.stickyNote: 1.0,
    AnnotationTool.textBox: 1.0,
  };

  // ------------------------------------------------------------------ getters

  int get currentPage => _currentPage;
  int get pageCount => _pageCount;
  double get zoom => _zoom;
  PdfViewLayoutMode get layoutMode => _layoutMode;
  ReadingColorMode get readingColorMode => _readingColorMode;
  bool get hudVisible => _hudVisible;
  bool get panelOpen => _panelOpen;
  ReaderPanel get panel => _panel;
  bool get searchActive => _searchActive;
  bool get isLoaded => _loaded;

  List<PdfAnnotation> get annotations => _annotations;
  int get annotationCount => _annotations.length;
  List<ForeignAnnotation> get foreignAnnotations => List.unmodifiable(_foreign);
  List<DocumentBookmark> get bookmarks => List.unmodifiable(_bookmarks);
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  AnnotationTool get activeTool => _tool;

  bool _toolsOpen = false;

  /// Whether the annotation tool dock is out. The resting reader leaves the
  /// whole pane to the page; the dock comes when asked for.
  bool get toolsOpen => _toolsOpen;

  /// Puts the dock away (back to browsing) or brings it out.
  void setToolsOpen(bool open) {
    if (_toolsOpen == open) return;
    _toolsOpen = open;
    if (!open) {
      _tool = AnnotationTool.browse;
      _selectedId = null;
    }
    notifyListeners();
  }

  /// A tool picked from the keyboard: the dock shows which one it is.
  void pickTool(AnnotationTool tool) {
    _toolsOpen = true;
    if (_tool == tool) {
      notifyListeners();
      return;
    }
    selectTool(tool);
  }
  AnnotationTool get lastMarkupTool => _lastMarkup;
  AnnotationTool get lastInkTool => _lastInk;
  AnnotationShapeKind get shapeKind => _shapeKind;
  bool get shapeFilled => _shapeFilled;
  double get textFontSize => _textFontSize;
  bool get stylusOnly => _stylusOnly;
  Color get activeColor => _colors[_tool] ?? AnnotationColors.swatches.first;
  double get strokeWidth => _widths[_tool] ?? 3;
  double get opacity => _opacities[_tool] ?? 1;
  String? get selectedAnnotationId => _selectedId;
  String get author => _author;

  PdfAnnotation? get selectedAnnotation {
    final id = _selectedId;
    if (id == null) return null;
    for (final a in _annotations) {
      if (a.id == id) return a;
    }
    return null;
  }

  List<PdfAnnotation> annotationsForPage(int page) => _byPage[page] ?? const [];
  int annotationCountForPage(int page) => _byPage[page]?.length ?? 0;
  bool isPageBookmarked(int page) => _bookmarks.any((b) => b.pageNumber == page);

  bool get pdfDirty => _pdfDirty;
  DateTime? get lastSavedAt => _lastSavedAt;
  String? get lastError => _lastError;

  PdfSyncState get syncState {
    if (_saving) return PdfSyncState.saving;
    if (!canWrite) return PdfSyncState.readOnly;
    if (_lastError != null && _pdfDirty) return PdfSyncState.failed;
    if (_detached) return PdfSyncState.detached;
    if (_pdfDirty) return PdfSyncState.pending;
    if (_annotations.isEmpty && _embeddedHash == null) return PdfSyncState.empty;
    return PdfSyncState.synced;
  }

  // -------------------------------------------------------------- loading

  /// Merges the sidecar with what the PDF itself carries.
  Future<void> loadPersistedState(EmbeddedAnnotations embedded, {DocumentAnnotationBundle? snapshot}) async {
    final sidecar = await (snapshot==null ? storage.loadBundleOrNull(filePath) : Future.value(snapshot));
    List<PdfAnnotation> anns;
    var dirty = false;
    if (embedded.hash == null) {
      anns = List.of(sidecar?.annotations ?? const <PdfAnnotation>[]);
      dirty = anns.isNotEmpty && !(sidecar?.detached ?? false);
    } else if (sidecar != null && sidecar.embeddedHash == embedded.hash) {
      anns = List.of(sidecar.annotations);
      dirty = sidecar.pdfDirty;
    } else {
      // The PDF was annotated elsewhere (another device, a colleague) — it wins.
      anns = List.of(embedded.lumina);
      if (sidecar != null && sidecar.pdfDirty) {
        final ids = anns.map((a) => a.id).toSet();
        anns.addAll(sidecar.annotations.where((a) => !ids.contains(a.id)));
        dirty = true;
      }
    }
    if (_disposed) return;
    sourceSignature = embedded.sourceSignature ?? sourceSignature;
    _replaceAnnotations(anns, edit: false);
    _foreign = List.of(embedded.foreign);
    _embeddedHash = embedded.hash;
    _pdfDirty = dirty;
    _detached = sidecar?.detached ?? false;
    _bookmarks = List.of(sidecar?.bookmarks ?? const <DocumentBookmark>[]);
    if (sidecar != null) {
      _currentPage = sidecar.lastPage.clamp(1, 999999);
      _layoutMode = PdfViewLayoutMode.tryName(sidecar.layoutMode) ?? _layoutMode;
      if (sidecar.colorMode != null) _readingColorMode = ReadingColorMode.fromName(sidecar.colorMode);
    }
    _loaded = true;
    notifyListeners();
    onStatsChanged?.call(annotationCount: _annotations.length);
  }

  // ----------------------------------------------------------------- view

  void updateViewportMetrics({int? page, int? totalPages, double? zoom}) {
    var changed = false;
    var pageChanged = false;
    if (totalPages != null && totalPages != _pageCount) {
      _pageCount = totalPages;
      changed = true;
    }
    if (page != null && page != _currentPage) {
      _currentPage = page;
      changed = pageChanged = true;
    }
    // Zoom changes every frame of a pinch. Nothing that listens to the
    // reader shows it (the zoom readout listens to the viewer), so it never
    // rebuilds the reader, its pages' marks or its panels.
    if (zoom != null) _zoom = zoom;
    if (!changed) return;
    notifyListeners();
    if (pageChanged || totalPages != null) {
      onStatsChanged?.call(
        lastPage: _currentPage,
        pageCount: _pageCount > 0 ? _pageCount : null,
        annotationCount: _annotations.length,
      );
      _scheduleSidecar(positionOnly: true);
    }
  }

  void setLayoutMode(PdfViewLayoutMode mode) {
    if (_layoutMode == mode) return;
    _layoutMode = mode;
    notifyListeners();
    _scheduleSidecar();
  }

  void setReadingColorMode(ReadingColorMode mode) {
    if (_readingColorMode == mode) return;
    _readingColorMode = mode;
    notifyListeners();
    _scheduleSidecar();
  }

  void setHudVisible(bool visible) {
    if (_hudVisible == visible) return;
    _hudVisible = visible;
    notifyListeners();
  }

  void toggleHud() => setHudVisible(!_hudVisible);

  void openPanel(ReaderPanel panel) {
    _panel = panel;
    _panelOpen = true;
    _hudVisible = true;
    notifyListeners();
  }

  void closePanel() {
    if (!_panelOpen) return;
    _panelOpen = false;
    notifyListeners();
  }

  void togglePanel([ReaderPanel? panel]) {
    if (_panelOpen && (panel == null || panel == _panel)) {
      closePanel();
    } else {
      openPanel(panel ?? _panel);
    }
  }

  void setSearchActive(bool active) {
    if (_searchActive == active) return;
    _searchActive = active;
    if (active) _hudVisible = true;
    notifyListeners();
  }

  int _searchFocusRequests = 0;

  /// Counts requests to put the keyboard in the search field (Ctrl+F while
  /// searching, after the page took the focus).
  int get searchFocusRequests => _searchFocusRequests;

  /// Opens search, or returns the keyboard to its field.
  void focusSearch() {
    _searchFocusRequests++;
    _hudVisible = true;
    _searchActive = true;
    notifyListeners();
  }

  // ---------------------------------------------------------------- tools

  void selectTool(AnnotationTool tool) {
    if (_tool == tool) return;
    _tool = tool;
    _selectedId = null;
    if (tool.isTextMarkup) _lastMarkup = tool;
    if (tool.isInk) _lastInk = tool;
    notifyListeners();
  }

  void selectGroup(ToolGroup group) {
    final tool = switch (group) {
      ToolGroup.markup => _lastMarkup,
      ToolGroup.ink => _lastInk,
      _ => group.defaultTool,
    };
    if (_tool == tool && group != ToolGroup.browse) {
      selectTool(AnnotationTool.browse);
    } else {
      selectTool(tool);
    }
  }

  void setShapeKind(AnnotationShapeKind kind) {
    if (_shapeKind == kind) return;
    _shapeKind = kind;
    notifyListeners();
  }

  void setShapeFilled(bool filled) {
    _shapeFilled = filled;
    notifyListeners();
  }

  void setActiveColor(Color color) {
    _colors[_tool] = color;
    notifyListeners();
  }

  void setStrokeWidth(double width) {
    _widths[_tool] = width;
    notifyListeners();
  }

  void setOpacity(double value) {
    _opacities[_tool] = value.clamp(0.15, 1.0);
    notifyListeners();
  }

  void setTextFontSize(double size) {
    _textFontSize = size.clamp(9.0, 40.0);
    notifyListeners();
  }

  void setStylusOnly(bool value) {
    _stylusOnly = value;
    notifyListeners();
  }

  void setAuthor(String author) => _author = author;

  void selectAnnotation(String? id) {
    if (_selectedId == id) return;
    _selectedId = id;
    notifyListeners();
  }

  String nextId() => _uuid.v4();

  // ------------------------------------------------------------ mutations

  void _snapshot() {
    if (_txSnapshot != null) return;
    _undo.add(_annotations);
    if (_undo.length > _maxHistory) _undo.removeAt(0);
    _redo.clear();
  }

  /// Starts a gesture that may update an annotation many times (drag,
  /// recolour preview); the whole gesture becomes one undo step.
  void beginTransaction() {
    if (_txSnapshot != null) return;
    _txVersion = _mutationVersion;
    _txSnapshot = _annotations;
  }

  void commitTransaction() {
    final snap = _txSnapshot;
    _txSnapshot = null;
    if (snap == null || _txVersion == _mutationVersion) return;
    _undo.add(snap);
    if (_undo.length > _maxHistory) _undo.removeAt(0);
    _redo.clear();
    _changed();
  }

  void addAnnotation(PdfAnnotation annotation, {bool select = false}) =>
      addAnnotations([annotation], selectFirst: select);

  /// Each page fragment of a single text selection belongs to the same undo step.
  void addAnnotations(List<PdfAnnotation> annotations, {bool selectFirst = false}) {
    if (annotations.isEmpty) return;
    _snapshot();
    _replaceAnnotations([..._annotations, ...annotations]);
    if (selectFirst) _selectedId = annotations.first.id;
    _changed();
  }

  void updateAnnotation(PdfAnnotation updated, {bool recordUndo = true}) {
    final idx = _annotations.indexWhere((a) => a.id == updated.id);
    if (idx < 0) return;
    if (recordUndo && _txSnapshot == null) _snapshot();
    final next = List<PdfAnnotation>.of(_annotations);
    next[idx] = updated.copyWithCommon(modifiedAt: DateTime.now());
    _replaceAnnotations(next);
    if (_txSnapshot != null && !recordUndo) {
      notifyListeners();
      return;
    }
    _changed();
  }

  PdfAnnotation? removeAnnotation(String id) {
    final idx = _annotations.indexWhere((a) => a.id == id);
    if (idx < 0) return null;
    final removed = _annotations[idx];
    final inTx = _txSnapshot != null;
    if (!inTx) _snapshot();
    _replaceAnnotations([..._annotations]..removeAt(idx));
    if (_selectedId == id) _selectedId = null;
    if (inTx) {
      notifyListeners();
    } else {
      _changed();
    }
    return removed;
  }

  int clearPageAnnotations(int page) {
    final count = annotationCountForPage(page);
    if (count == 0) return 0;
    _snapshot();
    _replaceAnnotations(_annotations.where((a) => a.pageNumber != page).toList());
    _selectedId = null;
    _changed();
    return count;
  }

  void undo() {
    if (_undo.isEmpty) return;
    _redo.add(_annotations);
    _replaceAnnotations(_undo.removeLast());
    _selectedId = null;
    _changed();
  }

  void redo() {
    if (_redo.isEmpty) return;
    _undo.add(_annotations);
    _replaceAnnotations(_redo.removeLast());
    _selectedId = null;
    _changed();
  }

  void _changed() {
    _pdfDirty = true;
    _lastError = null;
    notifyListeners();
    onStatsChanged?.call(
      lastPage: _currentPage,
      pageCount: _pageCount > 0 ? _pageCount : null,
      annotationCount: _annotations.length,
    );
    _scheduleSidecar();
  }

  // ------------------------------------------------------------ bookmarks

  void toggleBookmark(int page, {String? title}) {
    final i = _bookmarks.indexWhere((b) => b.pageNumber == page);
    if (i >= 0) {
      _bookmarks = [..._bookmarks]..removeAt(i);
    } else {
      _bookmarks = [
        ..._bookmarks,
        DocumentBookmark(
          id: _uuid.v4(),
          pageNumber: page,
          title: (title?.trim().isNotEmpty ?? false) ? title!.trim() : '第 $page 页',
          createdAt: DateTime.now(),
        ),
      ]..sort((a, b) => a.pageNumber.compareTo(b.pageNumber));
    }
    notifyListeners();
    _scheduleSidecar();
  }

  void renameBookmark(String id, String title) {
    final i = _bookmarks.indexWhere((b) => b.id == id);
    if (i < 0) return;
    final next = List.of(_bookmarks);
    next[i] = next[i].copyWith(title: title.trim().isEmpty ? '第 ${next[i].pageNumber} 页' : title.trim());
    _bookmarks = next;
    notifyListeners();
    _scheduleSidecar();
  }

  void removeBookmark(String id) {
    _bookmarks = _bookmarks.where((b) => b.id != id).toList();
    notifyListeners();
    _scheduleSidecar();
  }

  // ------------------------------------------------------------- persistence

  DocumentAnnotationBundle currentBundleSnapshot() => DocumentAnnotationBundle(
    annotations: _annotations,
    bookmarks: List.unmodifiable(_bookmarks),
    lastPage: _currentPage,
    updatedAt: DateTime.now(),
    embeddedHash: _embeddedHash,
    pdfDirty: _pdfDirty,
    detached: _detached,
    layoutMode: _layoutMode.name,
    colorMode: _readingColorMode.name,
  );

  /// Whether the pending sidecar save carries an edit (rather than only the
  /// reading position).
  bool _sidecarForEdit = false;

  /// Edits are saved shortly after the last one. Turning pages only moves the
  /// reading position, which is saved once reading pauses (and whenever the
  /// app hides or closes), instead of rewriting every mark on each page.
  void _scheduleSidecar({bool positionOnly = false}) {
    if (positionOnly && _sidecarForEdit && (_sidecarDebounce?.isActive ?? false)) return;
    _sidecarDebounce?.cancel();
    _sidecarForEdit = !positionOnly;
    _sidecarDebounce = Timer(positionOnly ? const Duration(seconds: 4) : const Duration(milliseconds: 450), saveSidecar);
  }

  Future<void> saveSidecar() async {
    _sidecarDebounce?.cancel();
    _sidecarForEdit = false;
    if (!_loaded) return;
    try {
      await storage.saveBundle(filePath, currentBundleSnapshot());
    } catch (_) {}
  }

  /// Writes the annotations into the PDF file itself.
  Future<bool> saveToPdf({Map<String, String> quotes = const {}, bool force = false}) {
    return _enqueuePdf(() => _doSave(quotes, force));
  }

  Future<bool> _enqueuePdf(Future<bool> Function() action) {
    final previous = _saveInFlight ?? Future<bool>.value(true);
    final future = previous.then((_) => action(), onError: (Object _, StackTrace _) => action());
    _saveInFlight = future;
    return future.whenComplete(() {
      if (identical(_saveInFlight, future)) _saveInFlight = null;
    });
  }

  Future<bool> _doSave(Map<String, String> quotes, bool force) async {
    if (!_loaded || !canWrite) return false;
    if (_detached && !force) return true;
    if (!_pdfDirty && !force) return true;
    _saving = true;
    _lastError = null;
    if (!_disposed) notifyListeners();
    try {
      do {
        final startVersion = _mutationVersion;
        final snapshot = List<PdfAnnotation>.of(_annotations);
        final outcome = await files.saveInto(
          filePath, snapshot,
          author: _author,
          quotes: quotes,
          expectedSourceSignature: sourceSignature,
        );
        sourceSignature = outcome.sourceSignature;
        _embeddedHash = outcome.hash;
        _pdfDirty = _mutationVersion != startVersion;
        _detached = false;
        _lastSavedAt = DateTime.now();
        await saveSidecar();
      } while (_pdfDirty);
      return true;
    } catch (e) {
      _lastError = DocumentFileService.describeError(e);
      await saveSidecar();
      return false;
    } finally {
      _saving = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Removes Lumina's annotations from the PDF file (they stay in Lumina).
  Future<bool> detachFromPdf() => _enqueuePdf(_detach);

  Future<bool> _detach() async {
    if (!canWrite) return false;
    _saving = true;
    if (!_disposed) notifyListeners();
    try {
      sourceSignature = await files.revertWithSignature(filePath, expectedSourceSignature: sourceSignature);
      _embeddedHash = null;
      _pdfDirty = false;
      _detached = true;
      return true;
    } catch (e) {
      _lastError = DocumentFileService.describeError(e);
      return false;
    } finally {
      _saving = false;
      if (!_disposed) notifyListeners();
      await saveSidecar();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _sidecarDebounce?.cancel();
    if (_loaded) unawaited(storage.saveBundle(filePath, currentBundleSnapshot()).catchError((Object _) {}));
    super.dispose();
  }
}
