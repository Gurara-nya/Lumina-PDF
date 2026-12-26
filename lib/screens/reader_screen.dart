import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart' hide PdfAnnotation;

import '../dev/demo.dart';
import '../design/colors.dart';
import '../design/controls.dart';
import '../design/glass.dart';
import '../design/fold_layout.dart';
import '../design/motion.dart';
import '../design/overlays.dart';
import '../design/shapes.dart';
import '../design/shortcuts.dart';
import '../design/surface.dart';
import '../design/tokens.dart';
import '../models/annotation.dart';
import '../models/document_session.dart';
import '../models/preferences.dart';
import '../models/translation.dart';
import '../painting/annotation_painter.dart';
import '../services/markdown_export.dart';
import '../services/page_text_index.dart';
import '../services/pdf_export_service.dart';
import '../services/system_share.dart';
import '../state/app_controller.dart';
import '../state/reader_controller.dart';
import '../widgets/reader/annotation_editors.dart';
import '../widgets/reader/liquid_text_selection.dart';
import '../widgets/reader/page_layer.dart';
import '../widgets/reader/reader_chrome.dart';
import '../widgets/reader/reader_panels.dart';
import '../widgets/reader/text_actions.dart';
import '../widgets/reader/translation_panel.dart';
import '../widgets/translation_settings.dart';
import '../widgets/reader/viewport_sizing.dart';
import '../widgets/reader/page_navigation.dart';
import '../widgets/reader/tool_dock.dart';

/// The reader: PDF canvas with live annotation layers under floating glass.
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.tab,
    required this.app,
    required this.isActive,
    this.entering = false,
    this.painting,
    this.paperEntrance,
    this.launchRect,
  });

  final OpenDocumentTab tab;
  final AppController app;
  final bool isActive;
  final bool entering;
  final bool? painting;
  final Animation<double>? paperEntrance;
  final Rect? launchRect;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> with WidgetsBindingObserver, TickerProviderStateMixin {
  late final _chromeIn = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 190),
    value: widget.tab.status == TabStatus.ready && !widget.entering ? 1 : 0,
  );
  late final _paperIn = AnimationController(vsync: this, duration: const Duration(milliseconds: 145));
  late final _topArrival = Tween(begin: const Offset(0, -.14), end: Offset.zero).animate(_chromeIn);
  Timer? _previewDeadline, _loadingHint;
  bool _showLoadingHint = false;
  bool _releasingPaper = false;

  void _startChrome() {
    if (Motion.reduced(context)) {
      _chromeIn.value = 1;
    } else if (!_chromeIn.isCompleted && !_chromeIn.isAnimating) {
      _chromeIn.forward();
    }
  }

  void _startPaper() {
    if (!mounted || _releasingPaper) return;
    _releasingPaper = true;
    _previewDeadline?.cancel();
    if (Motion.reduced(context)) {
      _paperIn.value = 1;
      return;
    }
    _paperIn.animateTo(
      1,
      duration: Duration(milliseconds: (105 * (1 - _paperIn.value)).round()),
      curve: Curves.easeOutCubic,
    );
  }

  void _arrive() {
    _startChrome();
    if (Motion.reduced(context)) {
      _paperIn.value = 1;
      return;
    }
    if (widget.tab.renderPath != null && !_paperIn.isCompleted && _previewDeadline == null) {
      // Expose progressive previews and password/error UI even when a very
      // large page takes longer to reach its final raster resolution.
      _previewDeadline = Timer(const Duration(milliseconds: 240), _startPaper);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_tab.status == TabStatus.ready) _arrive();
  }

  late final ReaderController _c;
  final PdfViewerController _viewer = PdfViewerController();
  late final PdfTextSearcher _searcher;
  final FocusNode _focus = FocusNode(debugLabel: 'reader');

  /// pdfrx's own key handler (page and arrow keys, Ctrl+A, Ctrl+C). It only
  /// hears keys while it has focus, which it otherwise gets from a click.
  final FocusNode _pageFocus = FocusNode(debugLabel: 'reader page');

  /// The pointer that last touched the page (a double click selects a word,
  /// a double tap zooms).
  PointerDeviceKind _lastPageKind = PointerDeviceKind.touch;
  PdfDocument? _document;
  DocumentTextCache? _text;
  Future<List<PdfOutlineNode>>? _outline;
  bool _firstViewportPainted = false;
  FoldPanes? _lastLayout;
  ModalRoute<void>? _panelSheetRoute;
  FoldPanes get _panes => _lastLayout ?? FoldPanes.from(MediaQuery.of(context));
  bool get _sheetLayout => _panes.companion == null && _panes.primary.width < Insets.compactBreakpoint;
  final _primaryKey = GlobalKey();
  final _history = PageHistory();
  BuildContext get _paneContext => _primaryKey.currentContext ?? context;

  bool _stateLoaded = false;
  bool _jumpedInitial = false;

  bool _hasSelection = false, _applyingSelection = false;

  /// A mouse or pen button held on the page, perhaps selecting: the
  /// selection's toolbar waits for its release.
  bool _pointerSelecting = false;
  Rect? _selectionDocRect;
  PdfTextSelectionAnchor? _draggingSelectionAnchor;
  final Map<int, PdfPageText> _selectionCachedPages = {};

  // Besides the selection itself (read from the viewer as it changes), what
  // its outline, the loupe and the handles follow. They listen to these
  // themselves, so following a finger repaints them alone, never the reader
  // or the PDF viewer.
  final _handleDrag = ValueNotifier<SelectionHandleDrag?>(null);
  final _pageTouched = ValueNotifier<bool>(false);
  final _selectionPages = ValueNotifier<int>(0);
  Offset? _lastPointer;
  double _handleGrab = 0;
  final Set<int> _loadingSelectionPages = {};
  final _pagePointers = <int>{};
  Offset? _handledPreviewTap;
  ({int pointer, Offset origin, Duration start, String id})? _pendingPreview;
  Timer? _autoSave;
  Timer? _translateSoon;
  double? _lastTop;
  int _lastAutoSaveVersion = 0;
  String? _sessionPassword;
  int _passwordAttempts = 0;

  AppController get _app => widget.app;
  OpenDocumentTab get _tab => widget.tab;

  /// What the reader shows depends on its own state, the preferences and the
  /// open tabs, but not on the library's statistics (which change as pages
  /// turn and marks are added).
  late final Listenable _changes = Listenable.merge([
    _app.settings,
    _app.workspace,
    _c,
    _app.translation.open,
    _app.translation.layout,
  ]);

  @override
  void initState() {
    super.initState();
    if (_tab.status == TabStatus.preparing) {
      _loadingHint = Timer(const Duration(milliseconds: 150), () {
        if (mounted && _tab.status == TabStatus.preparing) setState(() => _showLoadingHint = true);
      });
    }
    final prefs = _app.prefs;
    _c = ReaderController(
      filePath: _tab.path,
      title: _tab.title,
      storage: _app.storage,
      files: _app.files,
      canWrite: _tab.status == TabStatus.ready && _tab.canWrite,
      sourceSignature: _tab.sourceSignature,
      author: prefs.effectiveAuthor,
      initialColorMode: prefs.readingColorMode,
      initialLayout: prefs.layoutMode,
      onStatsChanged: ({lastPage, pageCount, annotationCount}) => _app.updateDocumentStats(
        filePath: _tab.path,
        lastPage: lastPage,
        pageCount: pageCount,
        annotationCount: annotationCount,
      ),
    );
    _searcher = PdfTextSearcher(_viewer)..addListener(_onSearchChanged);
    _c.addListener(_onReaderChanged);
    _app.settings.addListener(_onSettingsChanged);
    _viewer.addListener(_onViewerChanged);
    WidgetsBinding.instance.addObserver(this);
    _app.registerFlusher(_tab.id, _saveAll);
    if (_tab.status == TabStatus.ready) _loadState();
  }

  @override
  void didUpdateWidget(covariant ReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab.status != TabStatus.ready && _tab.status == TabStatus.ready) {
      _c.canWrite = _tab.canWrite;
      _c.sourceSignature = _tab.sourceSignature ?? _c.sourceSignature;
      _arrive();
      _loadState();
    } else if (_tab.status == TabStatus.ready &&
        oldWidget.tab.renderPath != null &&
        _tab.renderPath != null &&
        oldWidget.tab.renderPath != _tab.renderPath) {
      _c.canWrite = _tab.canWrite;
      _c.sourceSignature = _tab.sourceSignature ?? _c.sourceSignature;
      unawaited(
        _c
            .loadPersistedState(_tab.embedded, snapshot: _tab.initialBundle)
            .then((_) => _revealRequested()),
      );
    }
    if (oldWidget.isActive && !widget.isActive) {
      unawaited(_flushToPdf());
      _setImmersive(false);
    }
    if (!oldWidget.isActive && widget.isActive) _focusPage();
    _revealRequested();
  }

  Future<void> _loadState() async {
    if (_stateLoaded) return;
    _stateLoaded = true;
    await _c.loadPersistedState(_tab.embedded, snapshot: _tab.initialBundle);
    if (mounted && _c.isLoaded) {
      _app.registerLiveBundle(_tab.id, _c.currentBundleSnapshot);
    }
    _revealRequested();
  }

  // Android predictive back: when back would leave the reader, the reader
  // shrinks under the finger and closes into the library on commit.
  bool _backGesture = false;

  bool get _exitsOnBack =>
      widget.isActive &&
      _tab.status == TabStatus.ready &&
      !_c.searchActive &&
      _c.selectedAnnotationId == null &&
      !_hasSelection &&
      _c.activeTool.isBrowse &&
      !_c.toolsOpen &&
      !_c.panelOpen &&
      (ModalRoute.isCurrentOf(context) ?? true) &&
      !(ModalRoute.of(context)?.willHandlePopInternally ?? false);

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (!mounted || !_exitsOnBack) return false;
    _backGesture = true;
    _app.readerBack.begin(backEvent.swipeEdge == SwipeEdge.left ? -1 : 1);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (_backGesture) _app.readerBack.progress = backEvent.progress;
  }

  @override
  void handleCommitBackGesture() {
    if (!_backGesture) return;
    _backGesture = false;
    _app.readerBack.commit();
    _handleBack();
  }

  @override
  void handleCancelBackGesture() {
    if (!_backGesture) return;
    _backGesture = false;
    _app.readerBack.cancel();
  }


  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _app.unregisterFlusher(_tab.id);
    _app.unregisterLiveBundle(_tab.id);
    _autoSave?.cancel();
    _translateSoon?.cancel();
    _c.removeListener(_onReaderChanged);
    _app.settings.removeListener(_onSettingsChanged);
    _loadingHint?.cancel();
    _previewDeadline?.cancel();
    _chromeIn.dispose();
    _paperIn.dispose();
    _viewer.removeListener(_onViewerChanged);
    _viewer.visibleRenderState.removeListener(_onFirstPaint);
    _searcher
      ..removeListener(_onSearchChanged)
      ..dispose();
    _handleDrag.dispose();
    _pageTouched.dispose();
    _selectionPages.dispose();
    if (_app.prefs.autoSaveToPdf && _c.isLoaded && _c.pdfDirty && _c.canWrite) {
      unawaited(_c.saveToPdf());
    }
    _c.dispose();
    _focus.dispose();
    _pageFocus.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------- listeners

  void _onSettingsChanged() {
    final author = _app.prefs.effectiveAuthor;
    if (_c.author != author) _c.setAuthor(author);
  }

  void _onReaderChanged() {
    // A drawing tool and a text selection do not mix: the selection goes.
    if (!_c.activeTool.isBrowse && _hasSelection && _viewer.isReady) {
      unawaited(_viewer.textSelectionDelegate.clearTextSelection());
    }
    final v = _c.mutationVersion;
    if (_c.pdfDirty && _app.prefs.autoSaveToPdf && _c.canWrite && v != _lastAutoSaveVersion) {
      _lastAutoSaveVersion = v;
      _autoSave?.cancel();
      _autoSave = Timer(const Duration(seconds: 25), () => unawaited(_flushToPdf()));
    }
  }

  void _onViewerChanged() {
    if (!_viewer.isReady) return;

    _c.updateViewportMetrics(page: _viewer.pageNumber, zoom: _viewer.currentZoom);
    if (!_sheetLayout || !_app.prefs.autoHideHud) return;
    final top = _viewer.visibleRect.top;
    final last = _lastTop;
    _lastTop = top;
    if (last == null || !_c.activeTool.isBrowse || _c.searchActive) return;
    final delta = (top - last) * _viewer.currentZoom;
    if (delta > 18 && _c.hudVisible) {
      _c.setHudVisible(false);
      _setImmersive(true);
    } else if (delta < -18 && !_c.hudVisible) {
      _c.setHudVisible(true);
      _setImmersive(false);
    }
  }

  void _setImmersive(bool immersive) {
    if (!Platform.isAndroid) return;
    SystemChrome.setEnabledSystemUIMode(immersive ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
  }

  void _toggleHud() {
    _c.toggleHud();
    _setImmersive(!_c.hudVisible);
  }

  // -------------------------------------------------------------- saving

  Future<Map<String, String>> _computeQuotes() async {
    final cache = _text;
    if (cache == null) return const {};
    final out = <String, String>{};
    for (final a in _c.annotations) {
      if (a is TextMarkupAnnotation && a.quotedText.trim().isNotEmpty) continue;
      try {
        final idx = await cache.page(a.pageNumber);
        if (idx == null) continue;
        final ctx = idx.contextFor(a);
        var q = ctx.quote.isNotEmpty ? ctx.quote : ctx.sentence;
        if (q.length > 300) q = '${q.substring(0, 300)}…';
        if (q.isNotEmpty) out[a.id] = q;
      } catch (_) {}
    }
    return out;
  }

  /// Everything this reader still holds: persist the lightweight sidecar first
  /// (so marks, bookmarks and reading position are safe even if a slow PDF
  /// write hits the exit timeout), then flush the PDF when auto-write is on.
  Future<void> _saveAll() async {
    await _c.saveSidecar();
    await _flushToPdf();
  }

  Future<void> _flushToPdf() async {
    _autoSave?.cancel();
    if (!_app.prefs.autoSaveToPdf || !_c.isLoaded || !_c.pdfDirty || !_c.canWrite) return;
    await _c.saveToPdf(quotes: await _computeQuotes());
  }

  Future<void> _saveNow() async {
    if (!_c.canWrite) {
      final msg = _tab.embedded.encrypted
          ? '此 PDF 已加密，无法原地写入标准批注；可使用「导出图片版 PDF」或「导出 Markdown」。'
          : _tab.embedded.reconstructed
              ? '此 PDF 结构有损（仅恢复阅读），为保护原件已禁用原地写回；批注保存在 Lumina 中，可导出图片版 PDF 或 Markdown。'
              : '此文件只读，无法原地写入；可用「另存为带批注 PDF」。';
      AppToast.show(context, msg, kind: ToastKind.warning);
      return;
    }
    final ok = await _c.saveToPdf(quotes: await _computeQuotes(), force: true);
    if (!mounted) return;
    AppToast.show(
      context,
      ok ? '批注已写入 PDF，任何阅读器都能看到' : '写入失败：${_c.lastError ?? '未知错误'}',
      kind: ok ? ToastKind.success : ToastKind.error,
    );
  }

  String get _baseName => p.basenameWithoutExtension(_tab.title);

  Future<String> _buildMarkdown() => MarkdownExporter.build(
    title: _baseName,
    fileName: p.basename(_tab.path),
    pageCount: _c.pageCount,
    annotations: _c.annotations,
    foreign: _c.foreignAnnotations,
    bookmarks: _c.bookmarks,
    textOf: (page) => _text?.page(page) ?? Future.value(null),
    options: MarkdownExportOptions(includeContext: _app.prefs.mdIncludeContext),
  );

  Future<void> _copyMarkdown() async {
    final md = await _buildMarkdown();
    await Clipboard.setData(ClipboardData(text: md));
    if (!mounted) return;
    final n = _c.annotations.length + _c.foreignAnnotations.length;
    AppToast.show(context, '已复制 $n 条批注的 Markdown，可直接粘贴给 AI', kind: ToastKind.success, icon: Icons.content_paste_rounded);
  }

  Future<void> _exportMarkdown() async {
    final md = await _buildMarkdown();
    final path = await _app.files.saveBytesWithPicker(
      Uint8List.fromList(utf8.encode(md)),
      fileName: '${_baseName}_批注.md',
      mimeType: 'text/markdown',
      dialogTitle: '导出批注 Markdown',
    );
    if (!mounted || path == null) return;
    AppToast.show(context, '已导出 Markdown', kind: ToastKind.success, actionLabel: AppController.canRevealFiles ? '显示' : null, onAction: () => _app.revealInFolder(path));
  }

  /// Shares the PDF as Lumina shows it: the file itself once the marks are
  /// written into it, otherwise an annotated copy (including an empty mark
  /// list when every mark was just deleted locally).
  Future<void> _sharePdf([Rect? origin]) async {
    await _flushToPdf();
    var path = _tab.path;
    final marks = _c.annotations;
    final needsCopy = _c.pdfDirty || _c.syncState == PdfSyncState.detached;
    if (needsCopy) {
      try {
        path = await _app.files.shareCopy(
          _tab.path,
          marks,
          author: _app.prefs.effectiveAuthor,
          fileName: '$_baseName.pdf',
          quotes: await _computeQuotes(),
        );
      } catch (e) {
        if (!mounted) return;
        final proceed = await showAppAlert<bool>(
          context: context,
          title: '无法生成带最新批注的副本',
          message: '原因：${e.toString()}\n是否改为分享原始 PDF 文件？',
          actions: const [AlertAction('取消', false), AlertAction('分享原文件', true, preferred: true)],
        );
        if (proceed != true || !mounted) return;
      }
    }
    final ok = await SystemShare.file(path, title: _baseName, origin: origin);
    if (!ok && mounted) AppToast.show(context, '无法打开系统分享', kind: ToastKind.error);
  }

  Future<void> _shareMarkdown([Rect? origin]) async {
    final md = await _buildMarkdown();
    final ok = await SystemShare.text(md, title: '$_baseName 批注', origin: origin);
    if (!ok && mounted) AppToast.show(context, '无法打开系统分享', kind: ToastKind.error);
  }

  Future<void> _exportPdfCopy({required bool forAi}) async {
    if (_tab.embedded.encrypted) {
      AppToast.show(context, '加密 PDF 不支持写入标准批注，请改用「导出图片版 PDF」或「导出 Markdown」。', kind: ToastKind.warning);
      return;
    }
    final quotes = await _computeQuotes();
    try {
      final path = await _app.files.exportCopy(
        _tab.path,
        _c.annotations,
        author: _app.prefs.effectiveAuthor,
        suggestedName: forAi ? '${_baseName}_AI批注版.pdf' : '${_baseName}_批注.pdf',
        withIndexPages: forAi,
        documentTitle: _baseName,
        quotes: quotes,
      );
      if (!mounted || path == null) return;
      AppToast.show(
        context,
        forAi ? '已导出：批注写入页面，并在末尾附批注索引页' : '已导出带标准批注的 PDF',
        kind: ToastKind.success,
        actionLabel: AppController.canRevealFiles ? '显示' : null,
        onAction: () => _app.revealInFolder(path),
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.show(context, '导出失败：$e', kind: ToastKind.error);
    }
  }

  Future<void> _exportFlattened() async {
    if (_document == null) {
      AppToast.show(context, '文档尚未加载或解锁，请先打开文档后再导出图片版 PDF', kind: ToastKind.warning);
      return;
    }
    final progress = ValueNotifier<String>('正在准备…');
    var dialogOpen = true;
    unawaited(showGlassDialog<void>(
      context: context,
      dismissible: false,
      maxWidth: 320,
      builder: (context) => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const MorphLoader(size: 52, contained: true),
            const SizedBox(height: 16),
            ValueListenableBuilder<String>(valueListenable: progress, builder: (context, v, _) => Text(v, style: context.text.bodyMedium)),
          ],
        ),
      ),
    ).whenComplete(() => dialogOpen = false));
    void closeDialog() {
      if (dialogOpen && mounted) {
        dialogOpen = false;
        Navigator.of(context, rootNavigator: true).pop();
      }
    }

    try {
      final cachedPassword = _sessionPassword;
      var triedPassword = false;
      final bytes = await PdfExportService().exportFlattened(
        sourcePath: _tab.renderPath ?? _tab.path,
        documentTitle: _baseName,
        annotations: _c.annotations,
        passwordProvider: cachedPassword == null
            ? null
            : () {
                if (triedPassword) return null;
                triedPassword = true;
                return cachedPassword;
              },
        onProgress: (i, n) => progress.value = '正在合成第 $i / $n 页',
      );
      closeDialog();
      if (!mounted) return;
      final path = await _app.files.saveBytesWithPicker(bytes, fileName: '${_baseName}_图片版.pdf', mimeType: 'application/pdf', dialogTitle: '导出图片版 PDF');
      if (mounted && path != null) {
        AppToast.show(
          context,
          '已导出图片版 PDF',
          kind: ToastKind.success,
          actionLabel: AppController.canRevealFiles ? '显示' : null,
          onAction: () => _app.revealInFolder(path),
        );
      }
    } catch (e) {
      closeDialog();
      if (mounted) AppToast.show(context, '导出失败：$e', kind: ToastKind.error);
    } finally {
      progress.dispose();
    }
  }

  Future<void> _detach() async {
    final ok = await showAppAlert<bool>(
      context: context,
      icon: Icons.restore_rounded,
      title: '从文件中移除 Lumina 批注？',
      message: 'PDF 将恢复为写入前的原始内容。批注仍保留在 Lumina 中，之后可随时再次写入。',
      actions: const [AlertAction('取消', false), AlertAction('移除', true, preferred: true, destructive: true)],
    );
    if (ok != true) return;
    final done = await _c.detachFromPdf();
    if (!mounted) return;
    AppToast.show(context, done ? '已还原原始 PDF' : '操作失败：${_c.lastError}', kind: done ? ToastKind.success : ToastKind.error);
  }

  // ------------------------------------------------------------ viewer bits

  PdfPageLayoutStrategy _layoutFor(PdfViewLayoutMode mode) => switch (mode) {
    PdfViewLayoutMode.continuous => const SequentialPagesLayout(margin: 20, spacing: 18, fitMode: PdfFitMode.none),
    PdfViewLayoutMode.singleSnap => const SequentialPagesLayout(margin: 20, spacing: 20, fitMode: PdfFitMode.fit),
    PdfViewLayoutMode.dualSpread => const FacingPagesLayout(margin: 20, coverPage: true, fitMode: PdfFitMode.fit),
    PdfViewLayoutMode.horizontal => const SequentialPagesLayout(scrollDirection: Axis.horizontal, margin: 20, spacing: 20, fitMode: PdfFitMode.fit),
  };

  PdfPaging? _pagingFor(PdfViewLayoutMode mode) => switch (mode) {
    PdfViewLayoutMode.singleSnap || PdfViewLayoutMode.horizontal => const PdfPaging(),
    _ => null,
  };

  void _goToPage(int page) {
    if (!_viewer.isReady) return;
    final target = page.clamp(1, math.max(1, _c.pageCount)).toInt();
    _history.record(_viewer.pageNumber ?? _c.currentPage, target);
    _viewer.goToPage(pageNumber: target);
  }

  void _goToDest(PdfDest dest) {
    if (!_viewer.isReady) return;
    _history.record(_viewer.pageNumber ?? _c.currentPage, dest.pageNumber);
    _viewer.goToDest(dest);
  }

  void _historyStep(bool forward) {
    if (!_viewer.isReady) return;
    final current = _viewer.pageNumber ?? _c.currentPage;
    final target = forward ? _history.forward(current) : _history.back(current);
    if (target != null) _viewer.goToPage(pageNumber: target);
  }

  Future<void> _openAnnotation(PdfAnnotation a) async {
    final compact = _sheetLayout;
    final sheet = _panelSheetRoute;
    _c.selectAnnotation(a.id);
    if (_viewer.isReady && a.pageNumber >= 1 && a.pageNumber <= _viewer.pageCount) {
      _history.record(_viewer.pageNumber ?? _c.currentPage, a.pageNumber);
      final layout = _viewer.layout.pageLayouts[a.pageNumber - 1];
      final b = a.bounds;
      final rect = Rect.fromLTRB(
        layout.left + b.left * layout.width,
        layout.top + b.top * layout.height,
        layout.left + b.right * layout.width,
        layout.top + b.bottom * layout.height,
      );
      await _viewer.ensureVisible(rect.inflate(80), duration: const Duration(milliseconds: 360));
    }
    if (compact && mounted && sheet?.isCurrent == true) sheet!.navigator?.pop();
  }

  PdfAnnotation? _annotationAt(Offset docPos) {
    if (!_viewer.isReady || _c.annotationCount == 0) return null;
    final hit = _viewer.getPdfPageHitTestResult(docPos, useDocumentLayoutCoordinates: true);
    if (hit == null) return null;
    final number = hit.page.pageNumber;
    final page = _viewer.layout.pageLayouts[number - 1];
    return hitTestPageAnnotation(
      _c.annotationsForPage(number),
      docPos - page.topLeft,
      page.size,
      tolerancePx: 10 / math.max(.2, _viewer.currentZoom),
    );
  }

  void _preview(PdfAnnotation a) {
    if (_c.selectedAnnotationId == a.id) return;
    if (_viewer.textSelectionDelegate.hasSelectedText) unawaited(_viewer.textSelectionDelegate.clearTextSelection());
    lightHaptic();
    _c.selectAnnotation(a.id);
  }

  /// Gives the keyboard to the page, unless something in the reader (the
  /// search field) is being typed into.
  void _focusPage() {
    if (!mounted || !widget.isActive) return;
    if (_typing) return;
    if (_viewer.isReady) {
      _pageFocus.requestFocus();
    } else {
      _focus.requestFocus();
    }
  }

  /// Whether the keyboard is in a text field.
  static bool get _typing {
    final context = FocusManager.instance.primaryFocus?.context;
    return context != null && (context.widget is EditableText || context.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  // Observe a short, stationary tap without claiming pdfrx's text selection,
  // scroll, or pinch recognizers. Its general tap waits for a possible double tap.
  void _pageDown(PointerDownEvent e) {
    _lastPageKind = e.kind;
    _pagePointers.add(e.pointer);
    _lastPointer = e.position;
    _pageTouched.value = true;
    _handledPreviewTap = null;
    _pendingPreview = null;
    if (e.kind != PointerDeviceKind.touch && e.buttons == kPrimaryButton && _c.activeTool.isBrowse && !_pointerSelecting) {
      setState(() => _pointerSelecting = true);
    }
    if (_pagePointers.length != 1 ||
        e.buttons != kPrimaryButton ||
        !_c.activeTool.isBrowse ||
        !_viewer.isReady ||
        _viewer.textSelectionDelegate.hasSelectedText) {
      return;
    }
    final doc = _viewer.globalToDocument(e.position);
    final a = doc == null ? null : _annotationAt(doc);
    if (a is TextMarkupAnnotation) {
      _pendingPreview = (pointer: e.pointer, origin: e.position, start: e.timeStamp, id: a.id);
    }
  }

  void _pageUp(PointerUpEvent e) {
    _pagePointers.remove(e.pointer);
    _pageTouched.value = _pagePointers.isNotEmpty;
    _settleSelection();
    final pending = _pendingPreview;
    _pendingPreview = null;
    if (pending == null ||
        pending.pointer != e.pointer ||
        !_viewer.isReady ||
        e.timeStamp - pending.start >= kLongPressTimeout ||
        (e.position - pending.origin).distance > kTouchSlop) {
      return;
    }
    final doc = _viewer.globalToDocument(e.position);
    final a = doc == null ? null : _annotationAt(doc);
    if (a != null && a.id == pending.id) {
      _handledPreviewTap = doc;
      _preview(a);
    }
  }

  bool _onGeneralTap(BuildContext context, PdfViewerController controller, PdfViewerGeneralTapHandlerDetails d) {
    if (!_c.activeTool.isBrowse) return true;
    switch (d.type) {
      case PdfViewerGeneralTapType.tap:
        final handled = _handledPreviewTap;
        _handledPreviewTap = null;
        // pdfrx may deliver the same tap after the user has already closed
        // the preview or started selecting another passage.
        if (handled != null && (d.documentPosition - handled).distance < 1) return true;
        final hit = _annotationAt(d.documentPosition);
        if (hit != null) { _preview(hit); return true; }
        if (_c.selectedAnnotationId != null) {
          _c.selectAnnotation(null);
          return true;
        }
        if (_hasSelection) return false;
        if (_sheetLayout) _toggleHud();
        return false;
      case PdfViewerGeneralTapType.secondaryTap:
        _showContextMenu(d.localPosition);
        return true;
      case PdfViewerGeneralTapType.doubleTap:
        if (_lastPageKind == PointerDeviceKind.touch) {
          _toggleZoomAt(d.documentPosition);
        } else {
          unawaited(_viewer.textSelectionDelegate.selectWord(d.documentPosition));
        }
        return true;
      default:
        return false;
    }
  }

  /// A double tap zooms in around the tapped point, and back out to the
  /// page width when already zoomed in.
  void _toggleZoomAt(Offset doc) {
    if (!_viewer.isReady || _viewer.layout.pageLayouts.isEmpty) return;
    final hit = _viewer.getPdfPageHitTestResult(doc, useDocumentLayoutCoordinates: true);
    final index = ((hit?.page.pageNumber ?? _viewer.pageNumber ?? _c.currentPage) - 1).clamp(0, _viewer.layout.pageLayouts.length - 1);
    final page = _viewer.layout.pageLayouts[index];
    final viewW = _viewer.visibleRect.width * _viewer.currentZoom;
    if (page.width <= 0 || viewW <= 40) return;
    final fit = ((viewW - 40) / page.width).clamp(0.25, 8.0);
    final zoomedIn = _viewer.currentZoom > fit * 1.3;
    _viewer.setZoom(zoomedIn ? Offset(page.center.dx, doc.dy) : doc, zoomedIn ? fit : (fit * 2.2).clamp(0.25, 8.0));
  }

  Future<void> _showContextMenu(Offset local) async {
    final global = _viewer.localToGlobal(local) ?? local;
    // Asked of the viewer: a selection made a moment ago may not have been
    // reported yet.
    final selected = liveTextSelection(_viewer) != null;
    final v = await showGlassMenu<String>(
      context: context,
      anchor: Rect.fromCenter(center: global, width: 2, height: 2),
      entries: [
        if (selected) ...[
          for (final a in TextAction.values) MenuItem(value: a.name, label: a.label, icon: a.icon),
          MenuItem(
            value: 'copy',
            label: '复制文字',
            icon: Icons.copy_rounded,
            shortcut: AppShortcuts.label(context, 'C'),
          ),
          MenuItem(
            value: 'translate',
            label: '翻译',
            icon: Icons.translate_rounded,
            shortcut: AppShortcuts.label(context, 'T'),
          ),
          const MenuDivider(),
        ],
        MenuItem(
          value: 'bookmark',
          label: _c.isPageBookmarked(_c.currentPage) ? '移除本页书签' : '为本页添加书签',
          icon: Icons.bookmark_border_rounded,
        ),
      ],
    );
    if (!mounted || v == null) return;
    if (v == 'copy') {
      await _copySelection();
    } else if (v == 'translate') {
      _translateSelection();
    } else if (v == 'bookmark') {
      _c.toggleBookmark(_c.currentPage);
    } else {
      await _applyTextAction(TextAction.values.byName(v));
    }
  }

  // ------------------------------------------------------- text selection

  /// pdfrx reports a changed selection only once it has stood still for
  /// 300 ms. When the pointer lifts, the toolbar and the shortcuts should not
  /// wait that long: pdfrx hears of the release right after this listener,
  /// so the selection is read as soon as it has.
  void _settleSelection() {
    scheduleMicrotask(() {
      if (!mounted) return;
      if (_pointerSelecting && _pagePointers.isEmpty) setState(() => _pointerSelecting = false);
      if (_viewer.isReady) _onTextSelectionChanged(_viewer.textSelectionDelegate);
    });
  }

  /// Keeps the toolbar, the shortcuts and the back button in step with the
  /// selection. The outline, loupe and handles read it from the viewer
  /// themselves, every frame it changes.
  void _onTextSelectionChanged(PdfTextSelection selection) {
    if (!mounted) return;
    final range = selection.textSelectionPointRange;
    final has = selection.hasSelectedText && range != null && _viewer.isReady;
    Rect? bounds;
    if (has) {
      if (range.start.isValid && range.end.isValid && range.start.text.pageNumber != range.end.text.pageNumber) {
        _warmIntermediateSelectionPages(range.start.text.pageNumber, range.end.text.pageNumber);
      }
      // A held handle hides the toolbar; its place is worked out on release.
      bounds = _draggingSelectionAnchor == null ? _selectionBounds(range) : _selectionDocRect;
      if (_c.selectedAnnotationId != null) _c.selectAnnotation(null);
      if (_draggingSelectionAnchor == null && !_pointerSelecting && _pagePointers.isEmpty) _scheduleTranslation();
    } else {
      _draggingSelectionAnchor = null;
      _handleDrag.value = null;
      _translateSoon?.cancel();
      _selectionGone();
    }
    if (_hasSelection != has || bounds != _selectionDocRect) {
      setState(() {
        _hasSelection = has;
        _selectionDocRect = bounds;
      });
    }
  }

  // ----------------------------------------------------------- translation

  /// Translates the selection once it has settled: right away when asked
  /// for, after a short pause when it happens by itself (划词即译).
  void _scheduleTranslation({bool explicit = false}) {
    final t = _app.translation;
    if (!widget.isActive) return;
    if (!explicit && !(t.settings.autoTranslate && t.hasKey)) return;
    _translateSoon?.cancel();
    _translateSoon = Timer(Duration(milliseconds: explicit ? 0 : 260), () async {
      if (!mounted || !_viewer.isReady) return;
      final selection = _viewer.textSelectionDelegate;
      if (!selection.hasSelectedText) return;
      if (!selection.isCopyAllowed) {
        if (explicit) AppToast.show(context, '此文档不允许复制文字，无法翻译', kind: ToastKind.warning);
        return;
      }
      final text = selection.selectedTextIfLoaded ?? await selection.getSelectedText();
      if (!mounted || text.trim().isEmpty || !selection.hasSelectedText) return;
      t.show();
      t.translate(text);
    });
  }

  void _translateSelection() {
    final t = _app.translation;
    if (!t.hasKey) t.show();
    _scheduleTranslation(explicit: true);
  }

  /// Ctrl+T: translates the selection, or opens (pinned) or closes the window.
  void _toggleTranslation() {
    final t = _app.translation;
    if (_hasSelection || liveTextSelection(_viewer) != null) {
      _translateSelection();
    } else if (t.open.value) {
      t.hide();
    } else {
      if (!t.layout.value.stays) t.updateLayout((l) => l.copyWith(pinned: true));
      t.show();
    }
  }

  /// A window that follows the selection leaves with it.
  void _selectionGone() {
    final t = _app.translation;
    if (widget.isActive && t.open.value && !t.layout.value.stays) t.hide();
  }

  Future<void> _setUpTranslation() => showTranslationSetup(context, _app.translation);

  /// Where the selection sits on the page, for its toolbar.
  Rect? _selectionBounds(PdfTextSelectionRange range) {
    if (!_viewer.isReady || !range.start.isValid || !range.end.isValid) return null;
    // The two handles already carry their character geometry, including
    // across pages. Locating this toolbar should never load intermediate pages.
    Rect at(PdfTextSelectionPoint point) {
      final i = point.text.pageNumber - 1;
      return point.text.charRects[point.index].toRectInDocument(
        page: _viewer.document.pages[i],
        pageRect: _viewer.layout.pageLayouts[i],
      );
    }

    var bounds = at(range.start).expandToInclude(at(range.end));
    if (range.start.text.pageNumber == range.end.text.pageNumber) {
      final pageRects = extractSelectionDocumentRects(range: range, viewer: _viewer)[range.start.text.pageNumber];
      if (pageRects != null && pageRects.isNotEmpty) bounds = pageRects.reduce((a, b) => a.expandToInclude(b));
    }
    return bounds;
  }

  Widget _buildSelectionHandle(
    BuildContext context,
    PdfTextSelectionAnchor anchor,
    PdfViewerTextSelectionAnchorHandleState state,
  ) => buildLiquidSelectionHandle(context, anchor, state, _viewer, drag: _handleDrag);

  Offset _calcSelectionHandleOffset(
    BuildContext context,
    PdfTextSelectionAnchor anchor,
    PdfViewerTextSelectionAnchorHandleState state,
  ) => calcLiquidSelectionHandleOffset(context, anchor, state, _viewer);

  Widget _buildSelectionMagnifier(
    BuildContext context,
    PdfTextSelectionAnchor anchor,
    PdfViewerSelectionMagnifierParams params,
    Widget content,
    Size contentSize,
    Offset pointer,
    Offset position,
  ) => buildLiquidSelectionMagnifier(
    context,
    anchor,
    params,
    content,
    contentSize,
    pointer,
    position,
    darkPage: _c.readingColorMode == ReadingColorMode.darkInvert,
    selection: () {
      final range = liveTextSelection(_viewer);
      if (range == null) return const [];
      final page = anchor.page.pageNumber;
      final rects = extractSelectionDocumentRects(
        range: range,
        viewer: _viewer,
        cachedPages: _selectionCachedPages,
      )[page];
      return rects == null ? const [] : mergeSelectionLines(rects);
    },
  );

  /// How far a held edge may be drawn from its character: about one.
  static double _reachOf(PdfTextSelectionAnchor anchor) => math.max(anchor.rect.width, anchor.rect.height * .35);

  // A held handle: the selection still snaps to characters (pdfrx), while
  // its outline and the handle follow the finger itself, every frame.
  void _onSelectionHandlePanStart(PdfTextSelectionAnchor anchor) {
    final edge = anchor.type == PdfTextSelectionAnchorType.a ? anchor.rect.left : anchor.rect.right;
    final p = _lastPointer;
    final finger = p == null || !_viewer.isReady ? null : _viewer.globalToDocument(p);
    // Where on the handle it was grabbed, so the edge does not jump to the finger.
    _handleGrab = finger == null ? 0 : edge - finger.dx;
    _handleDrag.value = SelectionHandleDrag(end: anchor.type, x: edge, reach: _reachOf(anchor));
    setState(() => _draggingSelectionAnchor = anchor);
  }

  void _onSelectionHandlePanUpdate(PdfTextSelectionAnchor anchor, Offset _) {
    _draggingSelectionAnchor = anchor;
    final held = _handleDrag.value, p = _lastPointer;
    final finger = held == null || p == null || !_viewer.isReady ? null : _viewer.globalToDocument(p);
    if (held != null && finger != null) {
      _handleDrag.value = SelectionHandleDrag(end: held.end, x: finger.dx + _handleGrab, reach: _reachOf(anchor));
    }
  }

  void _onSelectionHandlePanEnd(PdfTextSelectionAnchor _) {
    // The outline and the handle glide back onto the snapped character.
    _handleDrag.value = null;
    final range = liveTextSelection(_viewer);
    setState(() {
      _draggingSelectionAnchor = null;
      if (range != null) _selectionDocRect = _selectionBounds(range);
    });
  }

  void _warmIntermediateSelectionPages(int startPage, int endPage) {
    final doc = _document;
    if (doc == null || endPage - startPage <= 1) return;
    final current = _viewer.pageNumber ?? startPage;
    // Load nearby visible intermediate pages without scanning an entire book.
    final lo = math.max(startPage + 1, current - 2);
    final hi = math.min(endPage - 1, current + 2);
    for (var p = lo; p <= hi; p++) {
      if (_selectionCachedPages.containsKey(p) || !_loadingSelectionPages.add(p)) continue;
      if (p < 1 || p > doc.pages.length) continue;
      final page = doc.pages[p - 1];
      page.loadStructuredText().then((text) {
        _loadingSelectionPages.remove(p);
        if (!mounted || !identical(doc, _document)) return;
        _selectionCachedPages.remove(p);
        _selectionCachedPages[p] = text;
        // Keep selection page cache bounded (max 16 pages), preserving active range endpoints.
        while (_selectionCachedPages.length > 16) {
          final victim = _selectionCachedPages.keys.firstWhere(
            (k) => k != startPage && k != endPage && (k < lo || k > hi),
            orElse: () => _selectionCachedPages.keys.first,
          );
          _selectionCachedPages.remove(victim);
        }
        _selectionPages.value++;
      }).catchError((Object _) {
        _loadingSelectionPages.remove(p);
      });
    }
  }

  Future<void> _applyTextAction(TextAction action, [Color? pickedColor]) async {
    if (!_viewer.isReady || _applyingSelection) return;
    _applyingSelection = true;
    try {
      final sel = _viewer.textSelectionDelegate;
      final doc = _document;
      if (doc == null) return;
      final ranges = await sel.getSelectedTextRanges();
      if (!mounted || !identical(doc, _document)) return;
      final kind = action.kind;
      final color = pickedColor ?? action.color;
      final created = <TextMarkupAnnotation>[];
      for (final range in ranges) {
        if (range.pageNumber < 1 || range.pageNumber > doc.pages.length || range.end <= range.start) continue;
        final page = doc.pages[range.pageNumber - 1];
        final rects = PageTextIndex.selectionLines(page, range);
        if (rects.isEmpty) {
          for (final fragment in range.enumerateFragmentBoundingRects()) {
            final r = fragment.bounds.toRect(page: page);
            if (!r.isEmpty) {
              rects.add(NormRect.fromNormRect(Rect.fromLTRB(
                r.left / page.width, r.top / page.height, r.right / page.width, r.bottom / page.height)));
            }
          }
        }
        if (rects.isEmpty) continue;
        final a = TextMarkupAnnotation(
          id: _c.nextId(),
          pageNumber: range.pageNumber,
          colorValue: color.toARGB32(),
          opacity: kind == TextMarkupKind.highlight ? 0.5 : 0.92,
          createdAt: DateTime.now(),
          author: _c.author,
          markupKind: kind,
          rects: rects,
          quotedText: range.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
        );
        created.add(a);
      }
      if (created.isEmpty || !mounted || !identical(doc, _document)) return;
      final writing = action == TextAction.comment;
      final note = writing ? await showCommentEditor(_paneContext, created.first, composing: true) : null;
      if (!mounted || !identical(doc, _document) || (writing && (note == null || note.trim().isEmpty))) return;
      await sel.clearTextSelection();
      if (!mounted || !identical(doc, _document)) return;
      _c.addAnnotations([for (final a in created) note == null ? a : a.copyWith(comment: note)], selectFirst: writing);
      lightHaptic();
    } finally {
      _applyingSelection = false;
    }
  }

  Future<void> _copySelection() async {
    if (!_viewer.isReady) return;
    final ok = await _viewer.textSelectionDelegate.copyTextSelection();
    if (!mounted) return;
    AppToast.show(context, ok ? '已复制' : '此文档不允许复制文字', kind: ok ? ToastKind.success : ToastKind.warning);
  }

  // ------------------------------------------------------------- editors

  Future<void> _createNote(int page, NormPoint at, {String quote = ''}) async {
    final doc = _document;
    final r = await showNoteEditor(context, initialColor: _c.activeColor == Colors.transparent ? AnnotationColors.swatches.first : (_c.activeTool == AnnotationTool.stickyNote ? _c.activeColor : AnnotationColors.swatches.first), page: page, quote: quote);
    if (!mounted || !identical(doc, _document)) return;
    final draft = r?.value;
    if (draft == null || (draft.title.isEmpty && draft.content.isEmpty)) return;
    _c.addAnnotation(
      StickyNoteAnnotation(
        id: _c.nextId(),
        pageNumber: page,
        colorValue: draft.color.toARGB32(),
        opacity: 1,
        createdAt: DateTime.now(),
        author: _c.author,
        position: at,
        title: draft.title,
        content: draft.content,
        quotedText: quote,
      ),
      select: true,
    );
  }

  Future<void> _createTextBox(int page, NormPoint at) async {
    final doc = _document;
    final r = await showTextBoxEditor(
      context,
      initialColor: _c.activeTool == AnnotationTool.textBox ? _c.activeColor : const Color(0xFF1E293B),
      initialFontSize: _c.textFontSize,
    );
    if (!mounted || !identical(doc, _document)) return;
    final draft = r?.value;
    if (draft == null || draft.text.trim().isEmpty) return;
    _c.setTextFontSize(draft.fontSize);
    _c.addAnnotation(
      TextBoxAnnotation(
        id: _c.nextId(),
        pageNumber: page,
        colorValue: draft.color.toARGB32(),
        opacity: 1,
        createdAt: DateTime.now(),
        author: _c.author,
        position: at,
        text: draft.text,
        fontSize: draft.fontSize,
        hasBackground: draft.background,
      ),
      select: true,
    );
  }

  Future<void> _editAnnotation(PdfAnnotation a) async {
    final doc = _document;
    switch (a) {
      case StickyNoteAnnotation():
        final r = await showNoteEditor(context, existing: a, initialColor: a.color, page: a.pageNumber);
        if (!mounted || !identical(doc, _document) || r == null) return;
        final current = _c.annotations.where((x) => x.id == a.id).firstOrNull;
        if (current is! StickyNoteAnnotation) return;
        if (r.delete) {
          _deleteWithUndo(current);
        } else if (r.value != null) {
          _c.updateAnnotation(current.copyWith(title: r.value!.title, content: r.value!.content, colorValue: r.value!.color.toARGB32()));
        }
      case TextBoxAnnotation():
        final r = await showTextBoxEditor(context, existing: a, initialColor: a.color, initialFontSize: a.fontSize);
        if (!mounted || !identical(doc, _document) || r == null) return;
        final current = _c.annotations.where((x) => x.id == a.id).firstOrNull;
        if (current is! TextBoxAnnotation) return;
        if (r.delete) {
          _deleteWithUndo(current);
        } else if (r.value != null) {
          final d = r.value!;
          _c.updateAnnotation(current.copyWith(text: d.text, fontSize: d.fontSize, colorValue: d.color.toARGB32(), hasBackground: d.background));
        }
      default:
        await _editComment(a);
    }
  }

  Future<void> _editComment(PdfAnnotation a) async {
    final doc = _document;
    String quote = '';
    final idx = await _text?.page(a.pageNumber);
    if (idx != null) {
      final ctx = idx.contextFor(a);
      quote = ctx.quote.isNotEmpty ? ctx.quote : ctx.sentence;
    }
    if (!mounted || !identical(doc, _document)) return;
    final comment = await showCommentEditor(context, a, quote: quote);
    if (!mounted || !identical(doc, _document) || comment == null) return;
    final current = _c.annotations.where((x) => x.id == a.id).firstOrNull;
    if (current != null) _c.updateAnnotation(current.copyWithCommon(comment: comment));
  }

  void _deleteWithUndo(PdfAnnotation a) {
    final removed = _c.removeAnnotation(a.id);
    if (removed == null) return;
    AppToast.show(
      context,
      '已删除${a.typeLabel}',
      icon: Icons.delete_outline_rounded,
      actionLabel: '撤销',
      onAction: _c.undo,
    );
  }

  // ---------------------------------------------------------------- menus

  List<MenuEntry<String>> _exports(BuildContext context) => [
    if (_c.canWrite)
      MenuItem(
        value: 'save',
        label: '写入当前 PDF',
        icon: Icons.save_alt_rounded,
        shortcut: AppShortcuts.label(context, 'S'),
      ),
    if (!_tab.embedded.encrypted) ...[
      const MenuItem(value: 'copy_pdf', label: '另存为带批注 PDF…', icon: Icons.picture_as_pdf_outlined),
      const MenuItem(value: 'ai', label: '导出给 AI…', icon: Icons.smart_toy_outlined),
    ],
    const MenuItem(value: 'flat', label: '导出图片版 PDF…', icon: Icons.image_outlined),
    const MenuDivider(),
    const MenuItem(value: 'md', label: '导出 Markdown…', icon: Icons.description_outlined),
    const MenuItem(value: 'md_copy', label: '复制为 Markdown', icon: Icons.content_paste_rounded),
    const MenuItem(value: 'md_share', label: '分享批注 Markdown…', icon: Icons.ios_share_rounded),
  ];

  void _fitWidth() {
    if (!_viewer.isReady || _viewer.layout.pageLayouts.isEmpty) return;
    final idx = ((_viewer.pageNumber ?? _c.currentPage) - 1).clamp(0, _viewer.layout.pageLayouts.length - 1);
    final pageRect = _viewer.layout.pageLayouts[idx];
    if (pageRect.width <= 0) return;
    final viewW = _viewer.visibleRect.width * _viewer.currentZoom;
    if (viewW <= 40) return;
    final targetZoom = ((viewW - 40) / pageRect.width).clamp(0.25, 8.0);
    final centerY = _viewer.centerPosition.dy.clamp(pageRect.top, pageRect.bottom);
    _viewer.setZoom(Offset(pageRect.center.dx, centerY), targetZoom);
  }

  void _fitPage() {
    if (!_viewer.isReady || _viewer.layout.pageLayouts.isEmpty) return;
    final idx = ((_viewer.pageNumber ?? _c.currentPage) - 1).clamp(0, _viewer.layout.pageLayouts.length - 1);
    final pageRect = _viewer.layout.pageLayouts[idx];
    if (pageRect.width <= 0 || pageRect.height <= 0) return;
    final viewW = _viewer.visibleRect.width * _viewer.currentZoom;
    final viewH = _viewer.visibleRect.height * _viewer.currentZoom;
    if (viewW <= 40 || viewH <= 40) return;
    final targetZoom = math.min((viewW - 40) / pageRect.width, (viewH - 48) / pageRect.height).clamp(0.25, 8.0);
    _viewer.setZoom(pageRect.center, targetZoom);
  }

  void _resetZoom() {
    if (!_viewer.isReady) return;
    _viewer.setZoom(_viewer.centerPosition, 1.0);
  }

  Future<String?> _requestPassword() async {
    if (!mounted) return null;
    final retry = _passwordAttempts > 0;
    if (retry) _sessionPassword = null;
    _passwordAttempts++;
    final ctrl = TextEditingController();
    var obscure = true;
    try {
      final result = await showGlassDialog<String>(
        context: context,
        dismissible: false,
        maxWidth: 380,
        builder: (context) => StatefulBuilder(
          builder: (context, setModalState) => Padding(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const IconWell(icon: Icons.lock_outline_rounded, size: 36),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('输入 PDF 密码', style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                          Text(
                            retry ? '密码不正确，请重新输入' : '此文档已加密，输入密码后即可阅读',
                            style: context.text.bodySmall?.copyWith(color: retry ? context.scheme.error : null),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  obscureText: obscure,
                  onSubmitted: (v) => Navigator.of(context).pop(v),
                  decoration: InputDecoration(
                    hintText: '文档密码',
                    suffixIcon: IconButton(
                      tooltip: obscure ? '显示密码' : '隐藏密码',
                      icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
                      onPressed: () => setModalState(() => obscure = !obscure),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    PillButton(label: '取消', style: PillStyle.plain, compact: true, onPressed: () => Navigator.of(context).pop(null)),
                    const SizedBox(width: 8),
                    PillButton(label: '打开', compact: true, onPressed: () => Navigator.of(context).pop(ctrl.text)),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
      _sessionPassword = result;
      return result;
    } finally {
      ctrl.dispose();
    }
  }

  Future<void> _showMoreMenu(BuildContext anchor, [GlassMenuDrag? drag]) async {
    final pane = _panes.primary;
    final origin = globalRectOf(anchor);
    final v = await showGlassMenu<String>(
      context: anchor,
      anchor: origin,
      drag: drag,
      width: 254,
      entries: [
        if (pane.width - 24 < context.barButtonSize * 4 + 38) ...[
          const MenuItem(value: 'search', label: '搜索全文', icon: Icons.search_rounded),
          MenuItem(
            value: 'bookmark',
            label: _c.isPageBookmarked(_c.currentPage) ? '移除书签' : '添加书签',
            icon: Icons.bookmark_border_rounded,
          ),
        ],
        MenuBranch(
          label: '文档导航',
          icon: Icons.view_sidebar_outlined,
          entries: [
            const MenuItem(value: 'navigation', label: '页面 · 目录 · 批注', icon: Icons.view_sidebar_outlined),
            MenuItem(
              value: 'jump',
              label: '跳转到页面…',
              icon: Icons.numbers_rounded,
              shortcut: AppShortcuts.label(anchor, 'G'),
            ),
            const MenuDivider(),
            MenuItem(
              value: 'fitWidth',
              label: '适应宽度',
              icon: Icons.fit_screen_outlined,
              shortcut: AppShortcuts.label(anchor, '2', shift: true),
            ),
            MenuItem(
              value: 'fitPage',
              label: '适应整页',
              icon: Icons.crop_free_rounded,
              shortcut: AppShortcuts.label(anchor, '3', shift: true),
            ),
            if (_history.canBack) const MenuItem(value: 'historyBack', label: '返回上一处', icon: Icons.undo_rounded),
            if (_history.canForward) const MenuItem(value: 'historyForward', label: '前进到下一处', icon: Icons.redo_rounded),
            if (_app.openTabs.length > 1)
              for (final t in _app.openTabs)
                MenuItem(
                  value: 'tab:${t.id}',
                  label: t.title,
                  checked: t.id == _tab.id,
                  icon: Icons.description_outlined,
                ),
          ],
        ),
        MenuItem(
          value: 'tools',
          label: _c.toolsOpen ? '收起批注工具' : '批注工具',
          icon: Icons.draw_outlined,
          shortcut: context.isDesktop ? 'P' : null,
        ),
        const MenuItem(value: 'appearance', label: '版式与护眼', icon: Icons.tune_rounded),
        MenuBranch(
          label: '翻译',
          icon: Icons.translate_rounded,
          entries: [
            MenuItem(
              value: 'translateWindow',
              label: _app.translation.open.value ? '关闭翻译窗口' : '打开翻译窗口',
              icon: Icons.picture_in_picture_alt_rounded,
              shortcut: AppShortcuts.label(anchor, 'T'),
            ),
            MenuItem(
              value: 'translateAuto',
              label: '划词即译',
              icon: Icons.ads_click_rounded,
              checked: _app.translation.settings.autoTranslate,
            ),
            const MenuItem(value: 'translateSetup', label: '翻译服务设置…', icon: Icons.settings_outlined),
          ],
        ),
        const MenuItem(value: 'share', label: '分享…', icon: Icons.ios_share_rounded),
        if (AppController.canRevealFiles)
          const MenuItem(value: 'reveal', label: '打开文件所在位置', icon: Icons.folder_open_outlined),
        MenuBranch(label: '导出与分享', icon: Icons.file_download_outlined, entries: _exports(anchor)),
        if (_c.canUndo || _c.canRedo)
          MenuBranch(
            label: '批注历史',
            icon: Icons.history_rounded,
            entries: [
              MenuItem(value: 'undo', label: '撤销', icon: Icons.undo_rounded, enabled: _c.canUndo),
              MenuItem(value: 'redo', label: '重做', icon: Icons.redo_rounded, enabled: _c.canRedo),
            ],
          ),
        const MenuDivider(),
        MenuBranch(
          label: '文档选项',
          icon: Icons.description_outlined,
          entries: [
            if (context.isDesktop)
              const MenuItem(value: 'keys', label: '键盘快捷键', icon: Icons.keyboard_outlined, shortcut: 'F1'),
            if (_c.canWrite && (_tab.embedded.hash != null || _c.syncState == PdfSyncState.synced))
              const MenuItem(value: 'detach', label: '从文件移除 Lumina 批注…', icon: Icons.restore_rounded),
            MenuItem(
              value: 'close',
              label: '关闭文档',
              icon: Icons.close_rounded,
              shortcut: AppShortcuts.label(anchor, 'W'),
            ),
          ],
        ),
      ],
    );
    if (!mounted || v == null) return;
    if (v.startsWith('tab:')) {
      unawaited(_flushToPdf());
      _app.switchTab(v.substring(4));
      return;
    }
    switch (v) {
      case 'search':
        _c.setSearchActive(true);
      case 'bookmark':
        _c.toggleBookmark(_c.currentPage);
      case 'navigation':
        _showPanel(_c.panel);
      case 'jump':
        await _promptJump();
      case 'fitWidth':
        _fitWidth();
      case 'fitPage':
        _fitPage();
      case 'historyBack':
        _historyStep(false);
      case 'historyForward':
        _historyStep(true);
      case 'appearance':
        await _showAppearance(_paneContext);
      case 'tools':
        _toggleTools();
      case 'translateWindow':
        if (_app.translation.open.value) {
          _app.translation.hide();
        } else {
          _toggleTranslation();
        }
      case 'translateAuto':
        unawaited(_app.translation.updateSettings((s) => s.copyWith(autoTranslate: !s.autoTranslate)));
      case 'translateSetup':
        await _setUpTranslation();
      case 'undo':
        _c.undo();
      case 'redo':
        _c.redo();
      case 'save':
        await _saveNow();
      case 'copy_pdf':
        await _exportPdfCopy(forAi: false);
      case 'ai':
        await _exportPdfCopy(forAi: true);
      case 'flat':
        await _exportFlattened();
      case 'md':
        await _exportMarkdown();
      case 'md_copy':
        await _copyMarkdown();
      case 'md_share':
        await _shareMarkdown(origin);
      case 'share':
        await _sharePdf(origin);
      case 'detach':
        await _detach();
      case 'reveal':
        if (!await _app.revealInFolder(_tab.path) && mounted) {
          AppToast.show(context, '找不到文件所在的文件夹，文件可能已被移动或删除', kind: ToastKind.warning);
        }
      case 'keys':
        await _showShortcuts();
      case 'close':
        await _close();
    }
  }

  Future<void> _showDocumentsMenu(BuildContext anchor, [GlassMenuDrag? drag]) async {
    final tabs = _app.openTabs;
    final v = await showGlassMenu<String>(
      context: anchor,
      anchor: globalRectOf(anchor),
      drag: drag,
      width: 300,
      entries: [
        const MenuSection('打开的文档'),
        for (final t in tabs)
          MenuItem(
            value: 'tab:${t.id}',
            label: p.basenameWithoutExtension(t.title),
            icon: t.id == _tab.id ? Icons.description_rounded : Icons.description_outlined,
            checked: t.id == _tab.id,
          ),
        const MenuDivider(),
        MenuItem(
          value: 'open',
          label: '打开其他 PDF…',
          icon: Icons.add_rounded,
          shortcut: AppShortcuts.label(anchor, 'O'),
        ),
        MenuItem(value: 'library', label: '回到$_shellName', icon: Icons.auto_stories_outlined),
        if (tabs.length > 1) const MenuItem(value: 'others', label: '关闭其他文档', icon: Icons.layers_clear_outlined),
      ],
    );
    if (!mounted || v == null) return;
    if (v.startsWith('tab:')) {
      final id = v.substring(4);
      if (id != _tab.id) {
        unawaited(_flushToPdf());
        _app.switchTab(id);
      }
      return;
    }
    switch (v) {
      case 'open':
        try {
          await _app.pickAndOpenPdf();
        } catch (e) {
          if (mounted) AppToast.show(context, '打开失败：$e', kind: ToastKind.error);
        }
      case 'library':
        _handleBackButton();
      case 'others':
        for (final t in tabs.where((t) => t.id != _tab.id).toList()) {
          _app.closeTab(t.id);
        }
    }
  }

  Future<void> _promptJump() async {
    if (_c.pageCount <= 0) return;
    final page = await showJumpToPage(_paneContext, current: _c.currentPage, count: _c.pageCount);
    if (page != null) _goToPage(page);
  }

  Future<void> _showAppearance(BuildContext anchor) async {
    await showAppSheet<void>(
      context: context,
      title: '版式与护眼',
      detents: const [0.56, 0.72],
      builder: (context, scroll) => ListenableBuilder(
        listenable: Listenable.merge([_app.settings, _c]),
        builder: (context, _) {
          final scrollSpeed = _app.prefs.mouseScrollSpeed.clamp(
            AppPreferences.minMouseScrollSpeed,
            AppPreferences.maxMouseScrollSpeed,
          );
          final isDefaultSpeed = (scrollSpeed - 1.0).abs() < 0.05;
          return ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 24),
            children: [
              const SectionLabel('页面排版'),
              SegmentedControl<PdfViewLayoutMode>(
                stacked: true,
                segments: [for (final m in PdfViewLayoutMode.values) Segment(m, m.label, icon: m.icon)],
                selected: _c.layoutMode,
                onChanged: _c.setLayoutMode,
              ),
              SectionLabel(
                '缩放适配',
                trailing: ListenableBuilder(
                  listenable: _viewer,
                  builder: (context, _) => StatusChip(label: '${((_viewer.isReady ? _viewer.currentZoom : _c.zoom) * 100).round()}%'),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: PillButton(
                      label: '适应宽度',
                      icon: Icons.fit_screen_outlined,
                      style: PillStyle.tonal,
                      compact: true,
                      onPressed: _fitWidth,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: PillButton(
                      label: '适应整页',
                      icon: Icons.crop_free_rounded,
                      style: PillStyle.tonal,
                      compact: true,
                      onPressed: _fitPage,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: PillButton(
                      label: '100%',
                      style: PillStyle.tonal,
                      compact: true,
                      onPressed: _resetZoom,
                    ),
                  ),
                ],
              ),
              const SectionLabel('页面滤镜（批注保持原色）'),
              Row(
                children: [
                  for (final m in ReadingColorMode.values)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: _ColorModeTile(mode: m, selected: _c.readingColorMode == m, onTap: () => _c.setReadingColorMode(m)),
                      ),
                    ),
                ],
              ),
              if (context.isDesktop) ...[
                SectionLabel(
                  '鼠标滚轮速度',
                  trailing: ElasticPress(
                    onTap: isDefaultSpeed ? null : () => _app.updatePrefs((p) => p.copyWith(mouseScrollSpeed: 1.0)),
                    enabled: !isDefaultSpeed,
                    pressedScale: 1.06,
                    builder: (context, _) => StatusChip(
                      label: '${scrollSpeed.toStringAsFixed(1)}×',
                      tone: isDefaultSpeed ? StatusTone.neutral : StatusTone.accent,
                    ),
                  ),
                ),
                Row(
                  children: [
                    Text('慢', style: context.text.labelSmall),
                    Expanded(
                      child: Slider(
                        value: scrollSpeed,
                        min: AppPreferences.minMouseScrollSpeed,
                        max: AppPreferences.maxMouseScrollSpeed,
                        divisions: 47,
                        label: '${scrollSpeed.toStringAsFixed(1)}×',
                        onChanged: (v) => _app.updatePrefs((p) => p.copyWith(mouseScrollSpeed: double.parse(v.toStringAsFixed(1)))),
                      ),
                    ),
                    Text('快', style: context.text.labelSmall),
                  ],
                ),
              ],
              const SizedBox(height: 18),
              PillButton(
                label: '设为所有文档的默认',
                style: PillStyle.tonal,
                expand: true,
                onPressed: () {
                  _app.updatePrefs((p) => p.copyWith(layoutMode: _c.layoutMode, readingColorMode: _c.readingColorMode));
                  Navigator.of(context).maybePop();
                },
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showShortcuts() => showGlassDialog<void>(
    context: context,
    maxWidth: 520,
    builder: (context) {
      final apple = AppShortcuts.isApple(context);
      String mod(String k, {bool shift = false}) => AppShortcuts.label(context, k, shift: shift, spaced: true);
      final rows = [
        ('N / H / U / S', '给选中文字写批注、高亮、加下划线或删除线'),
        ('V H U P M R N T E', '未选中文字时：浏览、高亮、下划线、钢笔、荧光笔、图形、便签、文字、橡皮'),
        (mod('T'), '翻译选中文字；未选中时打开或关闭翻译窗口'),
        ('PageDown / 空格 / Home / End', '翻页、回到开头或末尾'),
        ('双击', '鼠标选中一个词；触屏放大或复原'),
        (mod('S'), '把批注写入 PDF'),
        (mod('M', shift: true), '复制批注为 Markdown'),
        ('${mod('F')} / F3 / Shift + F3', '全文搜索 / 下一处 / 上一处'),
        (mod('G'), '跳转到页码'),
        (apple ? '⌘[ / ⌘]' : 'Alt + ← / →', '返回 / 前进到上次跳转的位置'),
        (apple ? '⌘Z / ⇧⌘Z' : 'Ctrl + Z / Ctrl + Y', '撤销 / 重做'),
        (mod('B'), '书签'),
        (apple ? '⌘= / ⌘- / ⌘0' : 'Ctrl + = / - / 0', '放大 / 缩小 / 重置为 100%'),
        (apple ? '⇧⌘2 / ⇧⌘3' : 'Ctrl + Shift + 2 / 3', '适应宽度 / 适应整页'),
        ('Delete', '删除选中的批注'),
        (apple ? '⌃Tab / ⌘W' : 'Ctrl + Tab / Ctrl + W', '切换 / 关闭文档'),
        ('Esc', '取消选择、退出工具、收起工具坞或关闭搜索'),
      ];
      return Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('键盘快捷键', style: context.text.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            for (final (k, v) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    SizedBox(
                      width: 190,
                      child: Text(
                        k,
                        style: context.text.labelLarge?.copyWith(fontFamily: apple ? 'Menlo' : 'Consolas'),
                      ),
                    ),
                    Expanded(child: Text(v, style: context.text.bodyMedium)),
                  ],
                ),
              ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerRight,
              child: PillButton(label: '好', compact: true, onPressed: () => Navigator.of(context).pop()),
            ),
          ],
        ),
      );
    },
  );

  Future<void> _close() async {
    await _flushToPdf();
    _app.closeTab(_tab.id);
  }

  void _togglePanel() {
    if (_panes.companion != null) {
      _c.openPanel(_c.panel == ReaderPanel.pages ? ReaderPanel.annotations : ReaderPanel.pages);
    } else if (_sheetLayout) {
      _openPanelSheet(_c.panel);
    } else {
      _c.togglePanel();
    }
  }

  void _showPanel(ReaderPanel panel) {
    if (_sheetLayout) {
      _openPanelSheet(panel);
    } else {
      _c.openPanel(panel);
    }
  }

  Widget _panel({ScrollController? scroll, BuildContext? sheet, bool waitForFirstPaint = false}) => ReaderPanelContent(
    controller: _c,
    document: waitForFirstPaint ? null : _document,
    outline: null,
    loadOutline: _outlineFor,
    searcher: _searcher,
    scrollController: scroll,
    onJumpToPage: (page) {
      _goToPage(page);
      if (sheet != null) Navigator.of(sheet).maybePop();
    },
    onJumpToDest: (dest) {
      _goToDest(dest);
      if (sheet != null) Navigator.of(sheet).maybePop();
    },
    onSearchResult: (index) {
      final matches = _searcher.matches;
      if (index < 0 || index >= matches.length) return;
      _history.record(_viewer.pageNumber ?? _c.currentPage, matches[index].pageNumber);
      _searcher.goToMatchOfIndex(index);
      if (sheet != null) Navigator.of(sheet).maybePop();
    },
    onOpenAnnotation: _openAnnotation,
    onExportMarkdown: _exportMarkdown,
    onCopyMarkdown: _copyMarkdown,
    onEditComment: _editAnnotation,
  );

  Future<void> _openPanelSheet(ReaderPanel panel) async {
    _c.openPanel(panel);
    await showAppSheet<void>(
      context: _paneContext,
      detents: const [0.6, 0.94],
      builder: (sheet, scroll) {
        _panelSheetRoute = ModalRoute.of<void>(sheet);
        return _panel(scroll: scroll, sheet: sheet);
      },
    );
    _panelSheetRoute = null;
    if (mounted && _panes.companion == null) _c.closePanel();
  }

  void _handleBack() {
    if (_c.searchActive) {
      _searcher.resetTextSearch();
      _c.setSearchActive(false);
    } else if (_c.selectedAnnotationId != null) {
      _c.selectAnnotation(null);
    } else if (_hasSelection && _viewer.isReady) {
      _viewer.textSelectionDelegate.clearTextSelection();
    } else if (!_c.activeTool.isBrowse) {
      _c.selectTool(AnnotationTool.browse);
    } else if (_c.toolsOpen) {
      _c.setToolsOpen(false);
    } else if (_c.panelOpen) {
      _c.closePanel();
    } else {
      _leave();
    }
  }

  /// Back to the shell page the document was opened from.
  void _leave() {
    unawaited(_flushToPdf());
    _setImmersive(false);
    _app.leaveReader();
  }

  /// Where leaving the reader goes, for labels.
  String get _shellName => switch (_app.page) {
    ShellPage.library => '书架',
    ShellPage.annotations => '批注',
    ShellPage.settings => '设置',
  };

  /// Reveals the annotation or external deep-link jump (page, quote, and
  /// incoming PaperBase highlights) the reader was opened for, once ready.
  void _revealRequested() {
    if (!mounted || !widget.isActive || !_viewer.isReady || !_c.isLoaded) return;
    final id = _app.takeFocus(_tab.id);
    if (id != null) {
      final target = _c.annotations.where((a) => a.id == id).firstOrNull;
      if (target != null) unawaited(_openAnnotation(target));
    }
    final ext = _app.takeExternalJump(_tab.id);
    if (ext != null) {
      unawaited(_applyExternalJump(ext));
    }
  }

  Future<void> _applyExternalJump(
    ({int? page, String? quote, List<Map<String, dynamic>> marks}) ext,
  ) async {
    if (!mounted || !_viewer.isReady) return;
    final doc = _document;
    final cache = _text;

    // 1. Materialize any PaperBase-authored highlights not yet in Lumina.
    if (ext.marks.isNotEmpty && doc != null && cache != null) {
      final existingIds = _c.annotations.map((a) => a.id).toSet();
      final imported = <PdfAnnotation>[];
      for (final m in ext.marks) {
        final markId = (m['id'] as String? ?? '').trim();
        final quote = (m['quote'] as String? ?? '').trim();
        if (markId.isEmpty || quote.isEmpty || existingIds.contains(markId)) {
          continue;
        }
        final pageNum = ((m['pageNumber'] as num?)?.toInt() ?? 1).clamp(
          1,
          doc.pages.length,
        );
        final idx = await cache.page(pageNum);
        if (idx == null || idx.isEmpty) continue;
        final range = _locateQuoteInPageText(
          idx.text,
          quote,
          hintOffset: (m['at'] as num?)?.toInt(),
        );
        if (range == null) continue;
        final pdfPage = doc.pages[pageNum - 1];
        final rects = idx.lineRects(
          range.$1,
          range.$2,
          pageAspect: pdfPage.height > 0 ? pdfPage.width / pdfPage.height : null,
        );
        if (rects.isEmpty) continue;
        final colorValue = (m['colorValue'] as num?)?.toInt() ?? 0xFFFFD43B;
        final comment = (m['comment'] as String? ?? '').trim();
        final createdAt =
            DateTime.tryParse(m['createdAt'] as String? ?? '') ?? DateTime.now();
        imported.add(
          TextMarkupAnnotation(
            id: markId,
            pageNumber: pageNum,
            colorValue: colorValue,
            opacity: 0.5,
            createdAt: createdAt,
            author: 'PaperBase',
            comment: comment,
            markupKind: TextMarkupKind.highlight,
            rects: rects,
            quotedText: quote,
          ),
        );
        existingIds.add(markId);
      }
      if (imported.isNotEmpty && mounted) {
        _c.addAnnotations(imported);
      }
    }

    if (!mounted || !_viewer.isReady) return;

    // 2. Jump to requested page and scroll/highlight requested quote.
    final targetPage = ext.page?.clamp(1, math.max(1, _c.pageCount)).toInt();
    if (targetPage != null) {
      _goToPage(targetPage);
    }

    final rawQuote = ext.quote?.trim() ?? '';
    if (rawQuote.isNotEmpty) {
      var scrolled = false;
      final searchPage = targetPage ?? _c.currentPage;
      if (doc != null &&
          cache != null &&
          searchPage >= 1 &&
          searchPage <= doc.pages.length) {
        final idx = await cache.page(searchPage);
        if (idx != null && !idx.isEmpty && mounted && _viewer.isReady) {
          final range = _locateQuoteInPageText(idx.text, rawQuote);
          if (range != null &&
              searchPage - 1 < _viewer.layout.pageLayouts.length) {
            final pdfPage = doc.pages[searchPage - 1];
            final rects = idx.lineRects(
              range.$1,
              range.$2,
              pageAspect:
                  pdfPage.height > 0 ? pdfPage.width / pdfPage.height : null,
            );
            if (rects.isNotEmpty) {
              var bounds = rects.first.asRect;
              for (final r in rects.skip(1)) {
                bounds = bounds.expandToInclude(r.asRect);
              }
              final layout = _viewer.layout.pageLayouts[searchPage - 1];
              final docRect = Rect.fromLTRB(
                layout.left + bounds.left * layout.width,
                layout.top + bounds.top * layout.height,
                layout.left + bounds.right * layout.width,
                layout.top + bounds.bottom * layout.height,
              );
              await _viewer.ensureVisible(
                docRect.inflate(80),
                duration: const Duration(milliseconds: 340),
              );
              scrolled = true;
            }
          }
        }
      }
      if (mounted && _viewer.isReady) {
        final snippet = _distinctiveSearchSnippet(rawQuote);
        if (snippet.isNotEmpty) {
          _searcher.startTextSearch(
            snippet,
            caseInsensitive: true,
            goToFirstMatch: !scrolled && targetPage == null,
          );
        }
      }
    }
  }

  static String _distinctiveSearchSnippet(String quote) {
    final clean = quote
        .replaceAll(RegExp(r'-\s+'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.length <= 48) return clean;
    final cut = clean.lastIndexOf(' ', 48);
    return cut >= 18 ? clean.substring(0, cut) : clean.substring(0, 48);
  }

  static (int, int)? _locateQuoteInPageText(
    String pageText,
    String quote, {
    int? hintOffset,
  }) {
    if (pageText.isEmpty || quote.trim().isEmpty) return null;
    // Build whitespace-tolerant normalized index map back into `pageText`.
    final normChars = <int>[];
    final origIdx = <int>[];
    var prevSpace = true;
    for (var i = 0; i < pageText.length; i++) {
      final cu = pageText.codeUnitAt(i);
      // Skip soft hyphen / line-wrap hyphen before newline.
      if ((cu == 0x2D || cu == 0xAD) &&
          i + 1 < pageText.length &&
          (pageText.codeUnitAt(i + 1) == 0x0A ||
              pageText.codeUnitAt(i + 1) == 0x0D)) {
        continue;
      }
      final isWs = cu <= 0x20 || cu == 0xA0;
      if (isWs) {
        if (!prevSpace) {
          normChars.add(0x20);
          origIdx.add(i);
          prevSpace = true;
        }
      } else {
        normChars.add(
          (cu >= 0x41 && cu <= 0x5A) ? (cu + 32) : cu,
        );
        origIdx.add(i);
        prevSpace = false;
      }
    }
    if (normChars.isNotEmpty && normChars.last == 0x20) {
      normChars.removeLast();
      origIdx.removeLast();
    }
    final hay = String.fromCharCodes(normChars);
    final needle = quote
        .toLowerCase()
        .replaceAll(RegExp(r'-\s+'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (needle.isEmpty) return null;

    for (final candidate in [
      needle,
      if (needle.length > 42) needle.substring(0, 42).trim(),
    ]) {
      var bestPos = -1;
      var bestDist = 1 << 30;
      var from = 0;
      while (true) {
        final pos = hay.indexOf(candidate, from);
        if (pos < 0) break;
        final origStart = origIdx[pos];
        final dist = hintOffset == null ? 0 : (origStart - hintOffset).abs();
        if (dist < bestDist) {
          bestDist = dist;
          bestPos = pos;
        }
        if (hintOffset == null) break;
        from = pos + 1;
      }
      if (bestPos >= 0) {
        final endNorm = (bestPos + candidate.length - 1).clamp(
          0,
          origIdx.length - 1,
        );
        return (origIdx[bestPos], origIdx[endNorm]);
      }
    }
    return null;
  }

  /// The reader's shortcuts, except those a text field being typed into needs
  /// for itself (letters, Backspace, Delete, Ctrl/⌘+Z, Ctrl/⌘+Y).
  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (!widget.isActive || event is KeyUpEvent) return KeyEventResult.ignored;
    final typing = _typing;
    for (final MapEntry(key: activator, value: action) in _shortcuts.entries) {
      if (!activator.accepts(event, HardwareKeyboard.instance)) continue;
      if (typing && _editsText(activator)) return KeyEventResult.ignored;
      action();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  static bool _editsText(ShortcutActivator activator) {
    if (activator is! SingleActivator) return false;
    final key = activator.trigger;
    if (!activator.control && !activator.alt && !activator.meta) {
      return key != LogicalKeyboardKey.escape && key != LogicalKeyboardKey.f1 && key != LogicalKeyboardKey.f3;
    }
    return (activator.control || activator.meta) && (key == LogicalKeyboardKey.keyZ || key == LogicalKeyboardKey.keyY);
  }

  /// F3 / Shift+F3: the next or previous match (or the search field).
  void _searchStep(bool forward) {
    if (!_c.searchActive || _searcher.matches.isEmpty) {
      _c.focusSearch();
      return;
    }
    unawaited(forward ? _searcher.goToNextMatch() : _searcher.goToPrevMatch());
  }

  int? _seenMatch;

  /// Jumping to a match (from the field, its arrows, F3 or the results) can
  /// be undone with Alt+←, as other jumps can.
  void _onSearchChanged() {
    final i = _searcher.currentIndex;
    if (i == _seenMatch) return;
    _seenMatch = i;
    final matches = _searcher.matches;
    if (i == null || i < 0 || i >= matches.length) return;
    _history.record(_viewer.isReady ? (_viewer.pageNumber ?? _c.currentPage) : _c.currentPage, matches[i].pageNumber);
  }

  Map<ShortcutActivator, VoidCallback> get _shortcuts {
    final apple = AppShortcuts.isApple(context);
    return {
      ...AppShortcuts.primary(LogicalKeyboardKey.keyO, () => _app.pickAndOpenPdf(), apple: apple),
      const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () => _historyStep(false),
      const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () => _historyStep(true),
      if (apple) ...{
        const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true): () => _historyStep(false),
        const SingleActivator(LogicalKeyboardKey.bracketRight, meta: true): () => _historyStep(true),
      },
      ...AppShortcuts.primary(LogicalKeyboardKey.keyG, _promptJump, apple: apple),
      ...AppShortcuts.primary(LogicalKeyboardKey.keyF, _c.focusSearch, apple: apple),
      const SingleActivator(LogicalKeyboardKey.f3): () => _searchStep(true),
      const SingleActivator(LogicalKeyboardKey.f3, shift: true): () => _searchStep(false),
      ...AppShortcuts.primary(LogicalKeyboardKey.keyS, _saveNow, apple: apple),
      ...AppShortcuts.primary(LogicalKeyboardKey.keyM, _copyMarkdown, apple: apple, shift: true),
      ...AppShortcuts.primary(LogicalKeyboardKey.keyZ, _c.undo, apple: apple),
      ...AppShortcuts.primary(LogicalKeyboardKey.keyZ, _c.redo, apple: apple, shift: true),
      ...AppShortcuts.primary(LogicalKeyboardKey.keyY, _c.redo, apple: apple),
      ...AppShortcuts.primary(LogicalKeyboardKey.keyB, () => _c.toggleBookmark(_c.currentPage), apple: apple),
      ...AppShortcuts.primary(LogicalKeyboardKey.equal, () => _viewer.isReady ? _viewer.zoomUp() : null, apple: apple),
      ...AppShortcuts.primary(LogicalKeyboardKey.minus, () => _viewer.isReady ? _viewer.zoomDown() : null, apple: apple),
      ...AppShortcuts.primary(LogicalKeyboardKey.digit0, _resetZoom, apple: apple),
      ...AppShortcuts.primary(LogicalKeyboardKey.digit1, _resetZoom, apple: apple, shift: true),
      ...AppShortcuts.primary(LogicalKeyboardKey.digit2, _fitWidth, apple: apple, shift: true),
      ...AppShortcuts.primary(LogicalKeyboardKey.digit3, _fitPage, apple: apple, shift: true),
      ...AppShortcuts.primary(LogicalKeyboardKey.keyW, _close, apple: apple),
      const SingleActivator(LogicalKeyboardKey.tab, control: true): () => _app.cycleTab(1),
      const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () => _app.cycleTab(-1),
      const SingleActivator(LogicalKeyboardKey.f1): _showShortcuts,
      ...AppShortcuts.primary(LogicalKeyboardKey.keyT, _toggleTranslation, apple: apple),
      const SingleActivator(LogicalKeyboardKey.escape): _handleBack,
      const SingleActivator(LogicalKeyboardKey.delete): () {
        final a = _c.selectedAnnotation;
        if (a != null) _deleteWithUndo(a);
      },
      const SingleActivator(LogicalKeyboardKey.backspace): () {
        final a = _c.selectedAnnotation;
        if (a != null) _deleteWithUndo(a);
      },
      if (_hasSelection) ...{
        const SingleActivator(LogicalKeyboardKey.keyN): () => _applyTextAction(TextAction.comment),
        const SingleActivator(LogicalKeyboardKey.keyH): () => _applyTextAction(TextAction.highlight),
        const SingleActivator(LogicalKeyboardKey.keyU): () => _applyTextAction(TextAction.underline),
        const SingleActivator(LogicalKeyboardKey.keyS): () => _applyTextAction(TextAction.strike),
      } else ...{
        // Tools, as the F1 sheet lists them.
        const SingleActivator(LogicalKeyboardKey.keyV): () => _c.pickTool(AnnotationTool.browse),
        const SingleActivator(LogicalKeyboardKey.keyH): () => _c.pickTool(AnnotationTool.highlight),
        const SingleActivator(LogicalKeyboardKey.keyU): () => _c.pickTool(AnnotationTool.underline),
        const SingleActivator(LogicalKeyboardKey.keyP): () => _c.pickTool(AnnotationTool.pen),
        const SingleActivator(LogicalKeyboardKey.keyM): () => _c.pickTool(AnnotationTool.marker),
        const SingleActivator(LogicalKeyboardKey.keyR): () => _c.pickTool(AnnotationTool.shape),
        const SingleActivator(LogicalKeyboardKey.keyN): () => _c.pickTool(AnnotationTool.stickyNote),
        const SingleActivator(LogicalKeyboardKey.keyT): () => _c.pickTool(AnnotationTool.textBox),
        const SingleActivator(LogicalKeyboardKey.keyE): () => _c.pickTool(AnnotationTool.eraser),
      },
    };
  }

  void _toggleTools() => _c.setToolsOpen(!_c.toolsOpen);

  void _clearPage() {
    final page = _c.currentPage;
    final removed = _c.clearPageAnnotations(page);
    if (removed == 0) {
      AppToast.show(context, '本页没有批注');
      return;
    }
    AppToast.show(
      context,
      '已清除第 $page 页的 $removed 条批注',
      icon: Icons.layers_clear_outlined,
      actionLabel: '撤销',
      onAction: _c.undo,
    );
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        // Every open reader stays mounted (and registered with the route);
        // only the one on screen answers back.
        if (!popped && widget.isActive) _handleBack();
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: Focus(
          focusNode: _focus,
          autofocus: widget.isActive,
          child: ListenableBuilder(
            listenable: _changes,
            builder: (context, _) => FoldWorkspace(
              primary: (pane, layout) => KeyedSubtree(key: _primaryKey, child: _viewport(pane, layout)),
              companion: _companion,
            ),
          ),
        ),
      ),
    );
  }

  Widget _companion(BuildContext context, FoldPanes layout) {
    return ColoredBox(
      color: context.colors.page,
      child: FadeTransition(
        opacity: _chromeIn,
        child: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: _tab.status == TabStatus.ready
                    ? _panel(waitForFirstPaint: !_firstViewportPainted)
                    : const SizedBox.expand(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _viewport(BuildContext context, FoldPanes layout) {
    _lastLayout = layout;
    final route = _panelSheetRoute;
    if (layout.companion != null && route != null) {
      _panelSheetRoute = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _panes.companion != null && route.isActive) route.navigator?.removeRoute(route);
      });
    }
    final compact = context.isCompact;
    final colors = context.colors;
    final scheme = context.scheme;
    final mode = _c.readingColorMode;
    final canvas = mode.canvasBackdrop(scheme, colors.page);
    final pad = MediaQuery.paddingOf(context);
    final hud = _c.hudVisible;
    final bar = context.barButtonSize;
    final topClear = pad.top + bar + 24;

    final panelOpen = !compact && layout.companion == null && _c.panelOpen;
    const panelW = 328.0;
    final paneSize = MediaQuery.sizeOf(context);
    final tr = _translationFrame(paneSize, pad, compact: compact, panelOpen: panelOpen, panelW: panelW, topClear: topClear);
    final bottomClear = pad.bottom + 20.0 + (_c.toolsOpen ? kToolDockClearance : 0) + tr.cover.bottom;

    final entrance = widget.paperEntrance;
    final localOrigin = widget.launchRect?.shift(-layout.primary.topLeft);
    return Stack(
      children: [
        Positioned.fill(
          child: ClipRSuperellipse(
            borderRadius: BorderRadius.zero,
            clipper: entrance == null ? null : _PaperEntranceClip(entrance, localOrigin),
            child: ColoredBox(
              color: canvas,
              child: Stack(
                children: [
                  // Canvas
                  SpringBuilder(
                    key: const ValueKey('reader-viewport-motion'),
                    value: (panelOpen ? panelW + 20 : 0) + tr.reserve.left,
                    spring: Motion.surface,
                    builder: (context, left, child) => SpringBuilder(
                      key: const ValueKey('reader-viewport-dock-motion'),
                      value: tr.reserve.right,
                      spring: Motion.surface,
                      builder: (context, right, child) =>
                          Positioned(left: left, right: right, top: 0, bottom: 0, child: child!),
                      child: child,
                    ),
                    child: RepaintBoundary(child: _viewerFor(canvas, topClear, bottomClear, mode)),
                  ),
                  if (_tab.status == TabStatus.ready && _tab.renderPath != null)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: AnimatedBuilder(
                          animation: _paperIn,
                          builder: (context, _) {
                            final v = _paperIn.value;
                            return v >= 1
                                ? const SizedBox.shrink()
                                : ColoredBox(
                                    key: const ValueKey('reading paper veil'),
                                    color: canvas.withValues(alpha: 1 - v),
                                  );
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (_tab.status == TabStatus.ready) ...[
          // Scroll-edge fade under the top bar.
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: topClear + 8,
            child: FadeTransition(
              opacity: _chromeIn,
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: hud ? 1 : 0,
                  duration: Motion.medium,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [canvas.withValues(alpha: 0.82), canvas.withValues(alpha: 0)],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Desktop side panel.
          if (!compact && layout.companion == null)
            SpringBuilder(
              key: const ValueKey('reader-sidebar-motion'),
              value: panelOpen ? 1 : 0,
              spring: Motion.surface,
              builder: (context, t, child) => !panelOpen && t < .001
                  ? const SizedBox.shrink()
                  : Positioned(
                      left: 14 - (1 - t) * (panelW + 30),
                      top: topClear,
                      bottom: 16 + pad.bottom,
                      width: panelW,
                      child: RepaintBoundary(child: Opacity(opacity: t.clamp(0.0, 1.0), child: child)),
                    ),
              child: LiquidGlass(
                borderRadius: 28,
                variant: GlassVariant.thick,
                shadow: GlassShadow.menu,
                child: Material(
                  type: MaterialType.transparency,
                  child: SurfaceScope(level: SurfaceLevel.page, child: _panel()),
                ),
              ),
            ),
          // Top bar
          SpringBuilder(
            key: const ValueKey('reader-toolbar-motion'),
            value: hud ? 1 : 0,
            spring: Motion.spatial,
            builder: (context, t, child) => Positioned(
              left: compact ? 12 : 16,
              right: compact ? 12 : 16,
              top: pad.top + 10 - (1 - t) * (bar + 40),
              child: IgnorePointer(
                ignoring: !hud,
                child: RepaintBoundary(child: Opacity(opacity: t.clamp(0.0, 1.0), child: child)),
              ),
            ),
            child: FadeTransition(
              key: const ValueKey('reader chrome arrival'),
              opacity: _chromeIn,
              child: SlideTransition(
                position: _topArrival,
                child: ReaderTopBar(
                  controller: _c,
                  title: _tab.title,
                  compact: compact,
                  companion: layout.companion != null,
                  searcher: _searcher,
                  onBack: _handleBackButton,
                  onShowResults: () => _showPanel(ReaderPanel.search),
                  onTogglePanel: _togglePanel,
                  onJumpPage: _promptJump,
                  onMore: _showMoreMenu,
                  onDocuments: _showDocumentsMenu,
                  onToggleTools: _toggleTools,
                  openCount: _app.openTabs.length,
                  backLabel: '返回$_shellName',
                ),
              ),
            ),
          ),
          // Page scrubber (desktop)
          if (!compact && _viewer.isReady && _c.pageCount > 1)
            Positioned(
              right: 14 + tr.reserve.right,
              top: topClear + 16,
              bottom: bottomClear,
              width: 210,
              child: RepaintBoundary(
                child: FadeTransition(
                  opacity: _chromeIn,
                  child: IgnorePointer(
                    ignoring: !hud,
                    child: AnimatedOpacity(
                      opacity: hud ? 1 : 0,
                      duration: Motion.medium,
                      child: PageScrubber(
                        viewer: _viewer,
                        document: _document,
                        pageCount: _c.pageCount,
                        currentPage: _c.currentPage,
                        onGoToPage: _goToPage,
                        onScrubJump: _history.record,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          // Annotation tools, when asked for.
          SpringBuilder(
            key: const ValueKey('reader-tools-motion'),
            value: _c.toolsOpen && hud ? 1 : 0,
            spring: Motion.spatial,
            builder: (context, t, child) => !_c.toolsOpen && t < .002
                ? const SizedBox.shrink()
                : Positioned(
                    left: 12 + pad.left + (panelOpen ? panelW + 20 : 0) + tr.reserve.left,
                    right: 12 + pad.right + tr.reserve.right,
                    bottom: math.max(pad.bottom + 14, tr.cover.bottom + 8) - (1 - t) * (kToolDockClearance + 24),
                    child: IgnorePointer(
                      ignoring: !_c.toolsOpen || t < .6,
                      child: RepaintBoundary(
                        child: Opacity(
                          opacity: t.clamp(0.0, 1.0),
                          child: Transform.scale(scale: .9 + .1 * t, alignment: Alignment.bottomCenter, child: child),
                        ),
                      ),
                    ),
                  ),
            child: Center(
              heightFactor: 1,
              child: ToolDock(controller: _c, compact: compact, onClearPage: _clearPage),
            ),
          ),
          if (widget.isActive)
            Positioned.fill(
              child: RepaintBoundary(
                child: FadeTransition(
                  opacity: _chromeIn,
                  child: TranslationOverlay(
                    key: const ValueKey('reader-translation'),
                    controller: _app.translation,
                    area: tr.area,
                    dockBounds: tr.dockBounds,
                    compact: compact,
                    onSetup: _setUpTranslation,
                    anchor: _selectionInPane,
                    anchorKey: _selectionDocRect,
                    anchorChanges: _viewer,
                    onCopied: (message) => AppToast.show(context, message, kind: ToastKind.success),
                  ),
                ),
              ),
            ),
          ..._buildFloatingPills(
            context,
            tr.reserve.copyWith(bottom: tr.cover.bottom + (_c.toolsOpen ? pad.bottom + kToolDockClearance : 0)),
          ),
        ],
        Positioned.fill(
          child: IgnorePointer(
            ignoring: _tab.status == TabStatus.ready,
            child: AnimatedSwitcher(
              duration: Motion.reduced(context) ? Duration.zero : const Duration(milliseconds: 140),
              child: _tab.status == TabStatus.failed || (_tab.status == TabStatus.preparing && _showLoadingHint)
                  ? KeyedSubtree(key: ValueKey(_tab.status), child: _buildStatusOverlay())
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      ],
    );
  }

  void _handleBackButton() => _leave();

  /// Where the translation window may float and dock in this pane, and the
  /// room a docked window takes from the page.
  ({Rect area, Rect dockBounds, EdgeInsets reserve, EdgeInsets cover}) _translationFrame(
    Size pane,
    EdgeInsets pad, {
    required bool compact,
    required bool panelOpen,
    required double panelW,
    required double topClear,
  }) {
    final t = _app.translation;
    final navRight = panelOpen ? 14 + panelW : 0.0;
    final dockBounds = compact
        ? Rect.fromLTRB(10 + pad.left, topClear, pane.width - 10 - pad.right, pane.height - 10 - pad.bottom)
        : Rect.fromLTRB(
            math.max(14 + pad.left, navRight + 14),
            topClear,
            pane.width - 14 - pad.right,
            pane.height - 16 - pad.bottom,
          );
    final ime = MediaQuery.viewInsetsOf(context).bottom;
    final area = Rect.fromLTRB(
      panelOpen ? navRight + 12 : 8 + pad.left,
      pad.top + context.barButtonSize + 18,
      // Clear of the page scrubber on wide windows.
      pane.width - pad.right - (compact ? 8 : 66),
      pane.height - math.max(pad.bottom + (_c.toolsOpen ? kToolDockClearance : 0), ime) - 8,
    );
    var reserve = EdgeInsets.zero, cover = EdgeInsets.zero;
    final layout = t.layout.value;
    final dock = TranslationOverlay.effectiveDock(layout.dock, compact: compact);
    if (t.open.value && dock.docked && _tab.status == TabStatus.ready) {
      final rect = TranslationOverlay.dockRect(dock, dockBounds, layout.dockExtent);
      reserve = switch (dock) {
        TranslationDock.right => EdgeInsets.only(right: pane.width - rect.left + 6),
        TranslationDock.left => EdgeInsets.only(left: rect.right + 6 - (panelOpen ? panelW + 20 : 0)),
        _ => EdgeInsets.zero,
      };
      // A shorter viewport would make the reader fit the whole page into it
      // and shrink the text; under a bottom dock the page keeps its width and
      // simply scrolls clear of it.
      if (dock == TranslationDock.bottom) cover = EdgeInsets.only(bottom: pane.height - rect.top + 6);
    }
    return (area: area, dockBounds: dockBounds, reserve: reserve, cover: cover);
  }

  /// The selection in this pane's coordinates, for a translation window that
  /// follows it.
  Rect? _selectionInPane() {
    final selection = _selectionDocRect;
    final pane = _primaryKey.currentContext?.findRenderObject() as RenderBox?;
    if (selection == null || !_hasSelection || !_viewer.isReady || pane == null || !pane.hasSize) return null;
    final origin = _viewer.localToGlobal(Offset.zero);
    if (origin == null) return null;
    return Rect.fromPoints(
      _viewer.documentToLocal(selection.topLeft),
      _viewer.documentToLocal(selection.bottomRight),
    ).shift(pane.globalToLocal(origin));
  }

  Widget _buildStatusOverlay() {
    if (_tab.status == TabStatus.failed) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Panel(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline_rounded, size: 40, color: context.scheme.error),
                const SizedBox(height: 12),
                Text('无法打开此 PDF', style: context.text.titleMedium),
                const SizedBox(height: 6),
                Text(_tab.error ?? '', textAlign: TextAlign.center, style: context.text.bodySmall),
                const SizedBox(height: 16),
                PillButton(label: '关闭', onPressed: () => _app.closeTab(_tab.id)),
              ],
            ),
          ),
        ),
      );
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const MorphLoader(size: 64, contained: true),
          const SizedBox(height: 16),
          Text('正在打开 ${p.basenameWithoutExtension(_tab.title)}', maxLines:1, overflow:TextOverflow.ellipsis, style: context.text.bodyMedium),
          TextButton(onPressed: _handleBackButton, child: Text('返回$_shellName')),
        ],
      ),
    );
  }

  Widget? _viewerWidget;
  Object? _viewerInputs;

  /// The PDF viewer, rebuilt only when something it shows changes. Most
  /// reader updates (a new mark, the selected annotation, tool options, the
  /// floating toolbar) leave it alone: the page layers listen to the reader
  /// controller themselves, so rebuilding pdfrx would only redo its layout.
  Widget _viewerFor(Color canvas, double topClear, double bottomClear, ReadingColorMode mode) {
    final inputs = (
      _tab.renderPath,
      _tab.initialPage,
      widget.painting ?? widget.isActive,
      canvas,
      topClear,
      bottomClear,
      mode,
      _c.activeTool.isBrowse,
      _c.stylusOnly,
      _c.layoutMode,
      _app.prefs.mouseScrollSpeed,
      Theme.of(context),
      _text,
    );
    final cached = _viewerWidget;
    if (cached != null && inputs == _viewerInputs) return cached;
    _viewerInputs = inputs;
    return _viewerWidget = _buildViewer(canvas, topClear, bottomClear, mode);
  }

  Widget _buildViewer(Color canvas, double topClear, double bottomClear, ReadingColorMode mode) {
    final render = _tab.renderPath;
    if (render == null) return const SizedBox.expand();
    final browse = _c.activeTool.isBrowse;
    final dark = context.colors.isDark;
    final pdf = PdfViewer.file(
      render,
      controller: _viewer,
      passwordProvider: _requestPassword,
      initialPageNumber: _tab.initialPage.clamp(1, 1 << 20),
      params: PdfViewerParams(
        isVisible: widget.painting ?? widget.isActive,
        backgroundColor: canvas,
        pageImageColorFilter: mode.pageColorFilter,
        sizeDelegateProvider:const ReaderViewportSizing(),
        layoutStrategy: _layoutFor(_c.layoutMode),
        paging: _pagingFor(_c.layoutMode),
        boundaryMargin: EdgeInsets.fromLTRB(28, topClear, 28, bottomClear),
        panEnabled: browse || _c.stylusOnly,
        scaleEnabled: true,
        pageDropShadow: BoxShadow(
          color: Colors.black.withValues(alpha: dark ? 0.5 : 0.12),
          blurRadius: 22,
          spreadRadius: -4,
          offset: const Offset(0, 8),
        ),
        interactionDelegateProvider: const PdfViewerScrollInteractionDelegateProviderPhysics(),
        keyHandlerParams: PdfViewerKeyHandlerParams(focusNode: _pageFocus),
        scrollByMouseWheel: 0.2 * _app.prefs.mouseScrollSpeed,
        textSelectionParams: PdfTextSelectionParams(
          enabled: browse,
          onTextSelectionChange: _onTextSelectionChanged,
          buildSelectionHandle: _buildSelectionHandle,
          calcSelectionHandleOffset: _calcSelectionHandleOffset,
          onSelectionHandlePanStart: _onSelectionHandlePanStart,
          onSelectionHandlePanUpdate: _onSelectionHandlePanUpdate,
          onSelectionHandlePanEnd: _onSelectionHandlePanEnd,
          magnifier: PdfViewerSelectionMagnifierParams(
            getMagnifierRectForAnchor: liquidMagnifierRect,
            builder: _buildSelectionMagnifier,
          ),
        ),
        viewerOverlayBuilder: (context, size, _) => [
          Positioned.fill(
            child: LiquidTextSelectionOverlay(
              viewer: _viewer,
              viewportSize: size,
              darkPage: mode == ReadingColorMode.darkInvert,
              drag: _handleDrag,
              tracking: _pageTouched,
              pages: _selectionPages,
              cachedPages: _selectionCachedPages,
            ),
          ),
        ],
        buildContextMenu: (context, params) => null,
        matchTextColor: const Color(0xFFFFD43B).withValues(alpha: 0.45),
        activeMatchTextColor: const Color(0xFFFF9500).withValues(alpha: 0.6),
        pagePaintCallbacks: [_searcher.pageTextMatchPaintCallback],
        onViewerReady: (document, controller) {
          if (!identical(_document,document)) {
            _document = document;
            _text = DocumentTextCache(document);
            _outline = null;
            _selectionCachedPages.clear();
            _selectionPages.value++;
            _loadingSelectionPages.clear();
            if(!_releasingPaper && !Motion.reduced(context)) {
              _paperIn.animateTo(.58,duration:const Duration(milliseconds:110),curve:Curves.easeOut);
            }
            _firstViewportPainted = false;
            _viewer.visibleRenderState.removeListener(_onFirstPaint);
            _viewer.visibleRenderState.addListener(_onFirstPaint);
            _onFirstPaint();
          }
          _c.updateViewportMetrics(totalPages: document.pages.length, page: controller.pageNumber ?? _tab.initialPage);
          if (!_jumpedInitial && _tab.initialPage > 1 && _tab.initialPage <= document.pages.length) {
            _jumpedInitial = true;
            controller.goToPage(pageNumber: _tab.initialPage);
          }
          if (mounted) setState(() {});
          if (widget.isActive && (_focus.hasPrimaryFocus || !_focus.hasFocus)) _focusPage();
          _revealRequested();
          if (kDemo.isNotEmpty) _runDemo();
        },
        onPageChanged: (page) {
          if (page != null) {
            _c.updateViewportMetrics(page: page);
            _app.recordPageTurn();
          }
        },
        onGeneralTap: _onGeneralTap,
        // pdfrx positions page overlays in viewport coordinates on every
        // scroll frame. A repaint boundary per page makes that a move of a
        // finished layer instead of repainting every mark on the page.
        pageOverlaysBuilder: (context, pageRect, page) => [
          RepaintBoundary(
            key: ValueKey('ann_${page.pageNumber}'),
            child: PageAnnotationLayer(
            pageNumber: page.pageNumber,
            pageSize: pageRect.size,
            controller: _c,
            loadText: _text?.page,
            darkPage: mode == ReadingColorMode.darkInvert,
            onCreateNote: (pg, at) => _createNote(pg, at),
            onCreateTextBox: (pg, at) => _createTextBox(pg, at),
            onOpenAnnotation: _editAnnotation,
            ),
          ),
        ],
        loadingBannerBuilder: (context, downloaded, total) => const Center(child: MorphLoader(size: 56, contained: true)),
        errorBannerBuilder: (context, error, stack, ref) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('无法显示此 PDF：$error', textAlign: TextAlign.center),
          ),
        ),
      ),
    );
    return Listener(onPointerDown: _pageDown, onPointerUp: _pageUp,
      onPointerMove: (e) {
        // Seen before pdfrx's handle drag hears of the move.
        _lastPointer = e.position;
        final pending = _pendingPreview;
        if (pending != null && (e.position - pending.origin).distance > kTouchSlop) _pendingPreview = null;
      }, onPointerCancel: (e) {
        _pagePointers.remove(e.pointer);
        _pageTouched.value = _pagePointers.isNotEmpty;
        _pendingPreview = null;
        _settleSelection();
      },
      child: Theme(
        // Hide pdfrx's flat per-fragment rects; LiquidTextSelectionOverlay draws
        // one unified Liquid Glass lens over all consecutive selected lines.
        data: Theme.of(context).copyWith(
          textSelectionTheme: Theme.of(context).textSelectionTheme.copyWith(selectionColor: Colors.transparent),
        ),
        child: pdf,
      ));
  }

  /// Visual QA states, only reachable with `--dart-define=LUMINA_DEMO=...`.
  Future<void> _runDemo() async {
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    if (!mounted) return;
    final parts = kDemo.split(',');
    if (parts.contains('panel')) _c.openPanel(ReaderPanel.annotations);
    if (parts.contains('select') && _c.annotations.isNotEmpty) _c.selectAnnotation(_c.annotations.first.id);
    if (parts.contains('pen')) _c.selectTool(AnnotationTool.pen);
    if (parts.contains('search')) _c.setSearchActive(true);
    if (parts.contains('menu')) {
      final size = MediaQuery.sizeOf(context);
      await showGlassMenu<String>(
        context: context,
        anchor: Rect.fromLTWH(size.width - 110, MediaQuery.paddingOf(context).top + 12, 90, 40),
        width: 296,
        entries: const [
          MenuSection('PDF'),
          MenuItem(value: 'save', label: '写入当前 PDF', subtitle: '已写入 PDF', icon: Icons.save_alt_rounded, shortcut: 'Ctrl+S'),
          MenuItem(value: 'copy', label: '另存为带批注 PDF…', subtitle: '标准批注，任何阅读器可见', icon: Icons.picture_as_pdf_outlined),
          MenuItem(value: 'ai', label: '导出给 AI…', subtitle: '另附一页批注索引（纯文本）', icon: Icons.smart_toy_outlined),
          MenuDivider(),
          MenuSection('Markdown'),
          MenuItem(value: 'md', label: '导出 Markdown…', subtitle: '页码 · 引用原句 · 批注内容', icon: Icons.description_outlined),
        ],
      );
    }
  }

  Future<List<PdfOutlineNode>> _outlineFor(PdfDocument doc) =>
      _outline ??= doc.loadOutline().catchError((Object _) => <PdfOutlineNode>[]);

  void _onFirstPaint() {
    if (!mounted || _firstViewportPainted || _viewer.visibleRenderState.value != PdfVisibleRenderState.ready) return;
    _viewer.visibleRenderState.removeListener(_onFirstPaint);
    _startPaper();
    setState(() => _firstViewportPainted = true);
  }

  /// Converts a page-normalised rect to viewer-local coordinates.
  Rect? _localRectOf(int page, Rect norm) {
    if (!_viewer.isReady || page < 1 || page > _viewer.pageCount) return null;
    final layout = _viewer.layout.pageLayouts[page - 1];
    final a = _viewer.documentToLocal(Offset(layout.left + norm.left * layout.width, layout.top + norm.top * layout.height));
    final b = _viewer.documentToLocal(Offset(layout.left + norm.right * layout.width, layout.top + norm.bottom * layout.height));
    return Rect.fromPoints(a, b);
  }

  List<Widget> _buildFloatingPills(BuildContext context, EdgeInsets docked) {
    final selected = _c.selectedAnnotation;
    final selection = _selectionDocRect;
    final wantsSelectionPill =
        selected == null && _hasSelection && selection != null && _draggingSelectionAnchor == null && !_pointerSelecting;
    final wantsVisible = selected != null || wantsSelectionPill;
    final Widget? popup = !wantsVisible
        ? null
        : selected == null
            ? TextSelectionActions(
                key: const ValueKey('selection-pill'),
                onAction: _applyTextAction,
                onCopy: _copySelection,
                onTranslate: _translateSelection,
              )
            : AnnotationPreview(
                key: ValueKey(selected.id),
                annotation: selected,
                onClose: () => _c.selectAnnotation(null),
                onEdit: () => _editAnnotation(selected),
                onDelete: () => _deleteWithUndo(selected),
                onColor: (c) => _c.updateAnnotation(selected.copyWithCommon(colorValue: c.toARGB32())),
                onCopy: (text) {
                  Clipboard.setData(ClipboardData(text: text));
                  AppToast.show(context, '已复制', kind: ToastKind.success);
                },
              );
    return [
      Positioned.fill(
        child: ListenableBuilder(
          listenable: _viewer,
          child: popup,
          builder: (context, child) {
            Rect? anchor;
            Rect? area;
            final pane = _primaryKey.currentContext?.findRenderObject() as RenderBox?;
            if (wantsVisible && _viewer.isReady && pane != null && pane.hasSize) {
              final local = selected == null
                  ? Rect.fromPoints(
                      _viewer.documentToLocal(selection!.topLeft),
                      _viewer.documentToLocal(selection.bottomRight),
                    )
                  : _localRectOf(selected.pageNumber, selected.bounds);
              final origin = _viewer.localToGlobal(Offset.zero);
              if (local != null && origin != null) {
                final offset = pane.globalToLocal(origin);
                anchor = local.shift(offset);
                final padding = MediaQuery.paddingOf(context);
                final ime = MediaQuery.viewInsetsOf(context);
                area = Rect.fromLTRB(
                  math.max(offset.dx, padding.left) + 8,
                  padding.top + (_c.hudVisible ? context.barButtonSize + 16 : 8),
                  pane.size.width - padding.right - 8 - docked.right,
                  pane.size.height - math.max(docked.bottom > 0 ? docked.bottom : padding.bottom, ime.bottom) - 8,
                );
              }
            }
            return AnimatedFloatingToolbar(
              key: const ValueKey('reader-floating-toolbar'),
              visible: wantsVisible,
              contentKey: selected?.id ?? (wantsSelectionPill ? 'selection-pill' : null),
              anchor: anchor,
              area: area,
              maxWidth: selected == null ? 372 : 310,
              child: child,
            );
          },
        ),
      ),
    ];
  }
}

class _ColorModeTile extends StatelessWidget {
  const _ColorModeTile({required this.mode, required this.selected, required this.onTap});

  final ReadingColorMode mode;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return ElasticPress(
      onTap: onTap,
      pressedScale: 1.05,
      builder: (context, _) => Column(
        children: [
          AnimatedContainer(
            duration: Motion.short,
            height: 64,
            decoration: ShapeDecoration(
              color: mode.swatch,
              shape: RoundedSuperellipseBorder(
                borderRadius: Corners.all(16),
                side: BorderSide(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 2.4 : 1),
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              'Aa',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: mode == ReadingColorMode.darkInvert ? const Color(0xFFE6E6E6) : const Color(0xFF2A2A2A),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(mode.label, style: context.text.labelMedium?.copyWith(color: selected ? scheme.primary : null, fontWeight: selected ? FontWeight.w700 : null)),
        ],
      ),
    );
  }
}


/// The page is laid out once at its final size. Only its paper outline moves;
/// the title and tool dock arrive independently of the edge of the clip.
class _PaperEntranceClip extends CustomClipper<RSuperellipse> {
  _PaperEntranceClip(this.phase, this.origin) : super(reclip: phase);
  final Animation<double> phase;
  final Rect? origin;
  @override
  RSuperellipse getClip(Size size) {
    final full = Offset.zero & size;
    final hit = origin?.intersect(full);
    final start = hit != null && !hit.isEmpty
        ? hit
        : Rect.fromCenter(center: full.center, width: size.width * .82, height: size.height * .82);
    final t = Curves.easeOutCubic.transform(phase.value.clamp(0.0, 1.0));
    return RSuperellipse.fromRectAndRadius(Rect.lerp(start, full, t)!, Radius.circular((1 - t) * Corners.xl));
  }

  @override
  bool shouldReclip(_PaperEntranceClip old) => old.phase != phase || old.origin != origin;
}
