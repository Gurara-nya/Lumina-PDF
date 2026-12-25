import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../design/colors.dart';
import '../design/controls.dart';
import '../design/overlays.dart';
import '../design/route_motion.dart';
import '../design/shapes.dart';
import '../design/surface.dart';
import '../design/tokens.dart';
import '../models/annotation.dart';
import '../models/document_session.dart';
import '../services/library_export.dart';
import '../services/system_share.dart';
import '../state/app_controller.dart';
import 'large_title.dart';

typedef _DocumentMarks = (RecentDocument, DocumentAnnotationBundle);

/// Every annotation across the library, grouped by document.
///
/// Tapping a mark opens its document at that mark. Leaving the reader comes
/// back here, scrolled where the user left off, with the list refreshed in
/// place: documents keep their order, so the marks under the finger stay put.
class AnnotationsScreen extends StatefulWidget {
  const AnnotationsScreen({super.key, required this.app});

  final AppController app;

  @override
  State<AnnotationsScreen> createState() => _AnnotationsScreenState();
}

class _AnnotationsScreenState extends State<AnnotationsScreen> {
  late Future<List<_DocumentMarks>> _data = _load();
  String _query = '';
  final _search = TextEditingController();

  /// Document paths in the order last shown.
  List<String>? _order;
  String? _activeTab;
  late ShellPage _page = app.page;

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    _activeTab = app.activeTabId;
    app.workspace.addListener(_onWorkspace);
  }

  @override
  void dispose() {
    app.workspace.removeListener(_onWorkspace);
    _search.dispose();
    super.dispose();
  }

  void _onWorkspace() {
    final active = app.activeTabId;
    final leftReader = _activeTab != null && active == null;
    _activeTab = active;
    // The page is kept while other tabs show: coming back to it, read again
    // what may have changed meanwhile (skip disk reads while hidden offstage).
    final shown = _page != ShellPage.annotations && app.page == ShellPage.annotations;
    _page = app.page;
    final visible = active == null && app.page == ShellPage.annotations;
    if (visible && (leftReader || shown) && mounted) {
      setState(() {
        _data = _load(keepOrder: true);
      });
    }
  }

  Future<List<_DocumentMarks>> _load({bool keepOrder = false}) async {
    // Prefer live in-memory bundles for open readers so newly added marks
    // appear immediately before the sidecar debounce settles; read closed
    // documents with bounded concurrency to avoid spawning dozens of isolates.
    final docs = app.recentDocuments;
    final bundles = List<DocumentAnnotationBundle?>.filled(docs.length, null);
    final toRead = <int>[];
    for (var i = 0; i < docs.length; i++) {
      final live = app.liveBundleFor(docs[i].path);
      if (live != null) {
        bundles[i] = live;
      } else {
        toRead.add(i);
      }
    }
    const batchSize = 6;
    for (var start = 0; start < toRead.length; start += batchSize) {
      final slice = toRead.sublist(start, math.min(start + batchSize, toRead.length));
      final loaded = await Future.wait([for (final i in slice) app.storage.loadBundleOrNull(docs[i].path)]);
      for (var j = 0; j < slice.length; j++) {
        bundles[slice[j]] = loaded[j];
      }
    }
    final out = <_DocumentMarks>[
      for (var i = 0; i < docs.length; i++)
        if (bundles[i] case final b? when b.annotations.isNotEmpty) (docs[i], b),
    ];
    final order = _order;
    if (keepOrder && order != null) {
      // Opening a document moves it to the front of the library; here it
      // stays where it was. New documents go first.
      final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
      final indexed = [for (var i = 0; i < out.length; i++) (i, out[i])];
      indexed.sort((a, b) {
        final ra = rank[a.$2.$1.path] ?? -1, rb = rank[b.$2.$1.path] ?? -1;
        return ra != rb ? ra.compareTo(rb) : a.$1.compareTo(b.$1);
      });
      out
        ..clear()
        ..addAll(indexed.map((e) => e.$2));
    }
    _order = [for (final e in out) e.$1.path];
    return out;
  }

  // A block body: setState must not be handed the Future.
  void _refresh() => setState(() {
    _data = _load();
  });

  Future<void> _open(RecentDocument d, {PdfAnnotation? at, Rect? origin}) async {
    if (!await File(d.path).exists()) {
      if (!mounted) return;
      final relocate = await showAppAlert<bool>(
        context: context,
        title: '找不到文件',
        message: '“${d.title}”可能已被移动或删除。\n${d.path}',
        actions: const [AlertAction('取消', false), AlertAction('重新定位…', true, preferred: true)],
      );
      if (relocate != true || !mounted) return;
      final picked = await FilePicker.pickFile(
        dialogTitle: '重新定位“${d.title}”',
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
      );
      final nextPath = picked?.path;
      if (picked == null || nextPath == null || nextPath.isEmpty || !mounted) return;
      final resolvedPath = Platform.isAndroid ? await app.importPickedPdf(nextPath) : nextPath;
      if (!mounted) return;
      final ok = await app.relocateRecent(d.path, resolvedPath);
      if (!mounted) return;
      if (!ok) {
        AppToast.show(context, '无法重新定位：目标文件无效或已在书架中', kind: ToastKind.warning);
        return;
      }
      _refresh();
      final updated = app.recentDocuments.where((doc) => p.equals(doc.path, p.normalize(resolvedPath))).firstOrNull;
      if (updated != null) {
        await app.openDocument(
          updated.path,
          customTitle: updated.title,
          isSample: updated.isSample,
          origin: origin,
          focusAnnotation: at?.id,
          focusPage: at?.pageNumber,
        );
      }
      return;
    }
    try {
      await app.openDocument(
        d.path,
        customTitle: d.title,
        isSample: d.isSample,
        origin: origin,
        focusAnnotation: at?.id,
        focusPage: at?.pageNumber,
      );
    } catch (e) {
      if (mounted) AppToast.show(context, '打开失败：$e', kind: ToastKind.error);
    }
  }

  Future<String> _markdown(RecentDocument d, DocumentAnnotationBundle b) async {
    if (!await File(d.path).exists()) {
      if (mounted) AppToast.show(context, '源文件不存在，导出的 Markdown 将不含原句上下文', kind: ToastKind.warning);
    }
    return buildMarkdownForFile(path: d.path, title: d.title, bundle: b, includeContext: app.prefs.mdIncludeContext);
  }

  Future<void> _export(RecentDocument d, DocumentAnnotationBundle b, {required bool copy}) async {
    final md = await _markdown(d, b);
    if (!mounted) return;
    if (copy) {
      await Clipboard.setData(ClipboardData(text: md));
      if (mounted) AppToast.show(context, '已复制 ${b.annotations.length} 条批注的 Markdown', kind: ToastKind.success);
      return;
    }
    final path = await app.files.saveBytesWithPicker(
      Uint8List.fromList(utf8.encode(md)),
      fileName: '${p.basenameWithoutExtension(d.title)}_批注.md',
      mimeType: 'text/markdown',
      dialogTitle: '导出批注 Markdown',
    );
    if (mounted && path != null) AppToast.show(context, '已导出 Markdown', kind: ToastKind.success);
  }

  Future<void> _share(RecentDocument d, DocumentAnnotationBundle b, Rect origin) async {
    final md = await _markdown(d, b);
    final ok = await SystemShare.text(md, title: '${p.basenameWithoutExtension(d.title)} 批注', origin: origin);
    if (!ok && mounted) AppToast.show(context, '无法打开系统分享', kind: ToastKind.error);
  }

  Future<void> _reveal(RecentDocument d) async {
    if (!await app.revealInFolder(d.path) && mounted) {
      AppToast.show(context, '找不到文件所在的文件夹，文件可能已被移动或删除', kind: ToastKind.warning);
    }
  }

  static List<PdfAnnotation> _matchingMarks(RecentDocument doc, DocumentAnnotationBundle bundle, String q) {
    final titleHit = q.isNotEmpty && doc.title.toLowerCase().contains(q);
    final anns = bundle.annotations.where((a) {
      if (q.isEmpty || titleHit) return true;
      final quote = a is TextMarkupAnnotation ? a.quotedText : '';
      return '${a.summaryText} $quote ${a.comment}'.toLowerCase().contains(q);
    }).toList()
      ..sort((a, b) => a.pageNumber.compareTo(b.pageNumber));
    return anns;
  }

  @override
  Widget build(BuildContext context) {
    final margin = Insets.page(context, maxContent: 1040);
    return FutureBuilder<List<_DocumentMarks>>(
      future: _data,
      builder: (context, snap) {
        final data = snap.data ?? const [];
        final filtered = [
          for (final (doc, bundle) in data)
            if (_matchingMarks(doc, bundle, _query) case final matches when matches.isNotEmpty) (doc, bundle, matches),
        ];
        final total = data.fold<int>(0, (s, e) => s + e.$2.annotations.length);
        return RefreshIndicator(
          onRefresh: () async {
            _refresh();
            await _data;
          },
          child: ArrivalCacheExtentBuilder(
            builder: (context, cacheExtent) => LargeTitleScrollView(
            cacheExtent: cacheExtent,
            maxContentWidth: 1040,
            title: '批注',
            subtitle: snap.hasData ? '共 $total 条，来自 ${data.length} 份文档' : '正在汇总…',
            actions: [
              GlassActionButton(icon: Icons.refresh_rounded, tooltip: '刷新', onPressed: _refresh),
            ],
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(margin, 0, margin, 12),
                sliver: SliverToBoxAdapter(
                  child: TextField(
                    controller: _search,
                    onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                    decoration: InputDecoration(
                      hintText: '搜索文档名、批注、引用与便签',
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空搜索',
                              icon: const Icon(Icons.close_rounded, size: 18),
                              onPressed: () {
                                _search.clear();
                                setState(() => _query = '');
                              },
                            ),
                      fillColor: context.colors.level(context.raisedSurfaceLevel),
                      border: OutlineInputBorder(borderRadius: Corners.all(Corners.pill), borderSide: BorderSide.none),
                      enabledBorder: OutlineInputBorder(borderRadius: Corners.all(Corners.pill), borderSide: BorderSide.none),
                    ),
                  ),
                ),
              ),
              // A refresh keeps the current list on screen until the new one
              // arrives, so the scroll position survives it.
              if (!snap.hasData && snap.connectionState != ConnectionState.done)
                const SliverFillRemaining(hasScrollBody: false, child: Center(child: MorphLoader(size: 56)))
              else if (data.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 120),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const IconWell(icon: Icons.edit_note_rounded, size: 64),
                          const SizedBox(height: 16),
                          Text('还没有批注', style: context.text.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 6),
                          Text('在阅读时高亮、手写或添加便签，所有批注都会汇总到这里。', style: context.text.bodySmall),
                        ],
                      ),
                    ),
                  ),
                )
              else if (filtered.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 120),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const IconWell(icon: Icons.search_off_rounded, size: 56),
                          const SizedBox(height: 14),
                          Text('没有匹配的批注', style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 6),
                          Text('换个关键词试试，或清空搜索查看全部 $total 条批注。', style: context.text.bodySmall),
                        ],
                      ),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(margin, 0, margin, 140),
                  sliver: SliverList.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 14),
                    itemBuilder: (context, i) {
                      final (doc, bundle, matches) = filtered[i];
                      return _DocumentAnnotations(
                        key: ValueKey(doc.path),
                        doc: doc,
                        bundle: bundle,
                        matches: matches,
                        onOpen: (origin) => _open(doc, origin: origin),
                        onOpenAnnotation: (a, origin) => _open(doc, at: a, origin: origin),
                        onExport: (copy) => _export(doc, bundle, copy: copy),
                        onShare: (origin) => _share(doc, bundle, origin),
                        onReveal: AppController.canRevealFiles ? () => _reveal(doc) : null,
                      );
                    },
                  ),
                ),
            ],
          ),
          ),
        );
      },
    );
  }
}

class _DocumentAnnotations extends StatefulWidget {
  const _DocumentAnnotations({
    super.key,
    required this.doc,
    required this.bundle,
    required this.matches,
    required this.onOpen,
    required this.onOpenAnnotation,
    required this.onExport,
    required this.onShare,
    required this.onReveal,
  });

  final RecentDocument doc;
  final DocumentAnnotationBundle bundle;
  final List<PdfAnnotation> matches;
  final ValueChanged<Rect> onOpen;
  final void Function(PdfAnnotation annotation, Rect origin) onOpenAnnotation;
  final ValueChanged<bool> onExport;
  final ValueChanged<Rect> onShare;
  final VoidCallback? onReveal;

  @override
  State<_DocumentAnnotations> createState() => _DocumentAnnotationsState();
}

class _DocumentAnnotationsState extends State<_DocumentAnnotations> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final anns = widget.matches;
    if (anns.isEmpty) return const SizedBox.shrink();
    final shown = _expanded ? anns : anns.take(4).toList();
    final scheme = context.scheme;
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const IconWell(icon: Icons.picture_as_pdf_rounded, size: 34),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.basenameWithoutExtension(widget.doc.title), maxLines: 1, overflow: TextOverflow.ellipsis, style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    Text('${anns.length} 条批注${widget.bundle.pdfDirty ? ' · 有改动未写入 PDF' : ''}', style: context.text.labelSmall),
                  ],
                ),
              ),
              MenuIconButton(
                icon: Icons.more_horiz_rounded,
                label: '文档操作',
                onMenu: (b, [drag]) async {
                  final anchor = globalRectOf(b);
                  final v = await showGlassMenu<String>(
                    context: b,
                    anchor: anchor,
                    drag: drag,
                    entries: [
                      const MenuItem(value: 'open', label: '打开文档', icon: Icons.menu_book_rounded),
                      const MenuItem(value: 'share', label: '分享批注…', icon: Icons.ios_share_rounded),
                      const MenuItem(value: 'md', label: '导出 Markdown…', icon: Icons.description_outlined),
                      const MenuItem(value: 'copy', label: '复制为 Markdown', icon: Icons.content_paste_rounded),
                      if (widget.onReveal != null)
                        const MenuItem(value: 'reveal', label: '打开文件所在位置', icon: Icons.folder_open_outlined),
                    ],
                  );
                  switch (v) {
                    case 'open':
                      widget.onOpen(anchor);
                    case 'share':
                      widget.onShare(anchor);
                    case 'md':
                      widget.onExport(false);
                    case 'copy':
                      widget.onExport(true);
                    case 'reveal':
                      widget.onReveal?.call();
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final a in shown)
            Padding(
              key: ValueKey(a.id),
              padding: const EdgeInsets.only(bottom: 6, right: 6),
              child: Builder(
                builder: (cell) => Panel(
                  radius: Corners.md,
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  semanticLabel: '打开第 ${a.pageNumber} 页的${a.typeLabel}',
                  onTap: () => widget.onOpenAnnotation(a, globalRectOf(cell)),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(width: 4, height: 32, margin: const EdgeInsets.only(right: 10), decoration: ShapeDecoration(color: a.color, shape: const StadiumBorder())),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('第 ${a.pageNumber} 页 · ${a.typeLabel}', style: context.text.labelSmall?.copyWith(fontWeight: FontWeight.w700)),
                            const SizedBox(height: 3),
                            if (a is TextMarkupAnnotation && a.quotedText.trim().isNotEmpty)
                              Text('“${a.quotedText.trim()}”', maxLines: 2, overflow: TextOverflow.ellipsis, style: context.text.bodyMedium?.copyWith(color: scheme.onSurface)),
                            if (a.comment.trim().isNotEmpty)
                              Text(a.comment.trim(), maxLines: 3, overflow: TextOverflow.ellipsis, style: context.text.bodySmall),
                            if (a is! TextMarkupAnnotation && a.comment.trim().isEmpty) Text(a.summaryText, style: context.text.bodySmall),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (anns.length > 4)
            Align(
              alignment: Alignment.centerLeft,
              child: PillButton(
                label: _expanded ? '收起' : '查看全部 ${anns.length} 条',
                style: PillStyle.plain,
                compact: true,
                onPressed: () => setState(() => _expanded = !_expanded),
              ),
            ),
        ],
      ),
    );
  }
}
