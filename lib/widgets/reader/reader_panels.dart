import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart' hide PdfAnnotation;

import '../../design/colors.dart';
import '../../design/controls.dart';
import '../../design/glass.dart';
import '../../design/motion.dart';
import '../../design/overlays.dart';
import '../../design/route_motion.dart';
import '../../design/shortcuts.dart';
import '../../design/surface.dart';
import '../../design/tokens.dart';
import '../../design/transitions.dart';
import '../../models/annotation.dart';
import '../../models/document_session.dart';
import '../../state/reader_controller.dart';

import 'page_navigation.dart';

/// Navigation and review panels: pages, outline, annotations, bookmarks and
/// search results. Hosted in a glass side panel (desktop) or a sheet (phone).
class ReaderPanelContent extends StatefulWidget {
  const ReaderPanelContent({
    super.key,
    required this.controller,
    required this.document,
    required this.outline,
    this.loadOutline,
    required this.searcher,
    required this.onJumpToPage,
    required this.onJumpToDest,
    required this.onOpenAnnotation,
    this.onSearchResult,
    required this.onExportMarkdown,
    required this.onCopyMarkdown,
    required this.onEditComment,
    this.scrollController,
    this.onClose,
  });

  final ReaderController controller;
  final PdfDocument? document;
  final List<PdfOutlineNode>? outline;
  final Future<List<PdfOutlineNode>> Function(PdfDocument)? loadOutline;
  final PdfTextSearcher searcher;
  final ValueChanged<int> onJumpToPage;
  final ValueChanged<PdfDest> onJumpToDest;
  final ValueChanged<PdfAnnotation> onOpenAnnotation;
  final ValueChanged<int>? onSearchResult;
  final VoidCallback onExportMarkdown;
  final VoidCallback onCopyMarkdown;
  final ValueChanged<PdfAnnotation> onEditComment;
  final ScrollController? scrollController;
  final VoidCallback? onClose;

  @override
  State<ReaderPanelContent> createState() => _ReaderPanelContentState();
}

class _ReaderPanelContentState extends State<ReaderPanelContent> {
  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return WidthBuilder(
      builder: (context, _) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final panel = c.panel;
          return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: SegmentedControl<ReaderPanel>(
                      iconsOnly: true,
                      height: 36,
                      segments: [for (final p in ReaderPanel.values) Segment(p, p.label, icon: p.icon)],
                      selected: panel,
                      onChanged: c.openPanel,
                    ),
                  ),
                  if (widget.onClose != null) ...[
                    const SizedBox(width: 8),
                    GlassButton(
                      icon: Icons.close_rounded,
                      size: 36,
                      tooltip: '收起',
                      onPressed: widget.onClose,
                      shadow: GlassShadow.none,
                    ),
                  ],
                ],
              ),
            ),
            if (panel == ReaderPanel.pages)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                child: PageNavigatorBar(page: c.currentPage, count: c.pageCount, onPage: widget.onJumpToPage),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
                child: Row(
                  children: [
                    Text(panel.label, style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                    const Spacer(),
                    Text(_countLabel(panel), style: context.text.labelMedium),
                  ],
                ),
              ),
            Expanded(
              child: DirectionalSwitcher(
                index: panel.index,
                distance: 44,
                child: KeyedSubtree(
                  key: ValueKey(panel),
                  child: switch (panel) {
                    ReaderPanel.pages => _PagesGrid(widget: widget),
                    ReaderPanel.outline => _OutlineList(widget: widget),
                    ReaderPanel.annotations => _AnnotationList(widget: widget),
                    ReaderPanel.bookmarks => _BookmarkList(widget: widget),
                    ReaderPanel.search => _SearchResults(widget: widget),
                  },
                ),
              ),
            ),
          ],
        );
        },
      ),
    );
  }

  String _countLabel(ReaderPanel p) {
    final c = widget.controller;
    return switch (p) {
      ReaderPanel.pages => c.pageCount > 0 ? '${c.currentPage} / ${c.pageCount}' : '',
      ReaderPanel.outline => '',
      ReaderPanel.annotations => '${c.annotations.length + c.foreignAnnotations.length} 条',
      ReaderPanel.bookmarks => '${c.bookmarks.length} 个',
      ReaderPanel.search => widget.searcher.matches.isEmpty ? '' : '${widget.searcher.matches.length} 处',
    };
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.title, required this.body});

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconWell(icon: icon, size: 56),
            const SizedBox(height: 14),
            Text(title, style: context.text.titleMedium),
            const SizedBox(height: 6),
            Text(body, textAlign: TextAlign.center, style: context.text.bodySmall),
          ],
        ),
      ),
    );
  }
}

class _PagesGrid extends StatelessWidget {
  const _PagesGrid({required this.widget});

  final ReaderPanelContent widget;

  @override
  Widget build(BuildContext context) {
    final doc = widget.document;
    final c = widget.controller;
    if (doc == null) return const Center(child: CircularProgressIndicator());
    final scheme = context.scheme;
    return ArrivalCacheExtentBuilder(
      builder: (context, cacheExtent) => GridView.builder(
      controller: widget.scrollController,
      scrollCacheExtent: cacheExtent == null ? null : ScrollCacheExtent.pixels(cacheExtent),
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 150,
        mainAxisSpacing: 14,
        crossAxisSpacing: 12,
        childAspectRatio: 0.66,
      ),
      itemCount: doc.pages.length,
      itemBuilder: (context, i) {
        final n = i + 1;
        final current = c.currentPage == n;
        final count = c.annotationCountForPage(n);
        return GestureDetector(
          onTap: () => widget.onJumpToPage(n),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Column(
              children: [
                Expanded(
                  child: AnimatedContainer(
                    duration: Motion.short,
                    padding: const EdgeInsets.all(3),
                    decoration: ShapeDecoration(
                      shape: RoundedSuperellipseBorder(
                        borderRadius: Corners.all(12),
                        side: BorderSide(color: current ? scheme.primary : Colors.transparent, width: 2.4),
                      ),
                    ),
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: ClipRSuperellipse(
                            borderRadius: Corners.all(9),
                            child: ColoredBox(
                              color: Colors.white,
                              child: PdfPageView(document: doc, pageNumber: n, maximumDpi: 72),
                            ),
                          ),
                        ),
                        if (c.isPageBookmarked(n))
                          Positioned(top: 0, right: 8, child: Icon(Icons.bookmark_rounded, size: 18, color: scheme.primary)),
                        if (count > 0) Positioned(bottom: 6, right: 6, child: CountBadge(count: count)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '$n',
                  style: context.text.labelMedium?.copyWith(
                    color: current ? scheme.primary : null,
                    fontWeight: current ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
    );
  }
}

class _OutlineList extends StatelessWidget {
  const _OutlineList({required this.widget});

  final ReaderPanelContent widget;

  @override
  Widget build(BuildContext context) {
    final doc = widget.document;
    if (widget.outline != null) return _list(context, widget.outline);
    if (doc == null || widget.loadOutline == null) return const Center(child: CircularProgressIndicator());
    return FutureBuilder<List<PdfOutlineNode>>(
      future: widget.loadOutline!(doc),
      builder: (context, data) => _list(context, data.data),
    );
  }

  Widget _list(BuildContext context, List<PdfOutlineNode>? nodes) {
    if (nodes == null) return const Center(child: CircularProgressIndicator());
    if (nodes.isEmpty) {
      return const _Empty(icon: Icons.toc_rounded, title: '没有内嵌目录', body: '这份 PDF 没有大纲。可以用页面缩略图或书签快速定位。');
    }
    return ListView.builder(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 24),
      itemCount: nodes.length,
      itemBuilder: (context, i) => _OutlineNode(node: nodes[i], depth: 0, widget: widget),
    );
  }
}

class _OutlineNode extends StatefulWidget {
  const _OutlineNode({required this.node, required this.depth, required this.widget});

  final PdfOutlineNode node;
  final int depth;
  final ReaderPanelContent widget;

  @override
  State<_OutlineNode> createState() => _OutlineNodeState();
}

class _OutlineNodeState extends State<_OutlineNode> {
  late bool _open = widget.depth == 0;

  @override
  Widget build(BuildContext context) {
    final node = widget.node;
    final scheme = context.scheme;
    final hasKids = node.children.isNotEmpty;
    final page = node.dest?.pageNumber;
    final current = page != null && page == widget.widget.controller.currentPage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          customBorder: Corners.shape(12),
          onTap: node.dest == null ? () => setState(() => _open = !_open) : () => widget.widget.onJumpToDest(node.dest!),
          child: Padding(
            padding: EdgeInsets.fromLTRB(8.0 + widget.depth * 16, 9, 8, 9),
            child: Row(
              children: [
                if (hasKids)
                  GestureDetector(
                    onTap: () => setState(() => _open = !_open),
                    child: AnimatedRotation(
                      turns: _open ? 0.25 : 0,
                      duration: Motion.short,
                      child: Icon(Icons.chevron_right_rounded, size: 18, color: scheme.onSurfaceVariant),
                    ),
                  )
                else
                  const SizedBox(width: 18),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    node.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.bodyMedium?.copyWith(
                      fontWeight: widget.depth == 0 ? FontWeight.w600 : FontWeight.w400,
                      color: current ? scheme.primary : null,
                    ),
                  ),
                ),
                if (page != null) Text('$page', style: context.text.labelSmall),
              ],
            ),
          ),
        ),
        if (hasKids)
          SpringSize(
            alignment: Alignment.topCenter,
            child: _open
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [for (final k in node.children) _OutlineNode(node: k, depth: widget.depth + 1, widget: widget.widget)],
                  )
                : const SizedBox(width: double.infinity),
          ),
      ],
    );
  }
}

enum _AnnFilter {
  all('全部'),
  markup('标记'),
  notes('笔记'),
  drawing('手绘/图形'),
  foreign('其他软件');

  const _AnnFilter(this.label);
  final String label;
}

class _AnnotationList extends StatefulWidget {
  const _AnnotationList({required this.widget});

  final ReaderPanelContent widget;

  @override
  State<_AnnotationList> createState() => _AnnotationListState();
}

sealed class _AnnRow {
  const _AnnRow();
}

final class _AnnPageHeaderRow extends _AnnRow {
  const _AnnPageHeaderRow(this.page);
  final int page;
}

final class _AnnMarkRow extends _AnnRow {
  const _AnnMarkRow(this.annotation);
  final PdfAnnotation annotation;
}

final class _AnnForeignSectionRow extends _AnnRow {
  const _AnnForeignSectionRow();
}

final class _AnnForeignMarkRow extends _AnnRow {
  const _AnnForeignMarkRow(this.annotation);
  final ForeignAnnotation annotation;
}

class _AnnotationListState extends State<_AnnotationList> {
  _AnnFilter _filter = _AnnFilter.all;
  String _query = '';
  (int, int, _AnnFilter, String)? _cacheKey;
  List<_AnnRow> _cachedRows = const [];

  bool _match(PdfAnnotation a, String q) {
    final okType = switch (_filter) {
      _AnnFilter.all => true,
      _AnnFilter.markup => a is TextMarkupAnnotation,
      _AnnFilter.notes => a is StickyNoteAnnotation || a is TextBoxAnnotation || a.comment.trim().isNotEmpty,
      _AnnFilter.drawing => a is InkAnnotation || a is ShapeAnnotation,
      _AnnFilter.foreign => false,
    };
    if (!okType) return false;
    if (q.isEmpty) return true;
    final quote = a is TextMarkupAnnotation ? a.quotedText : '';
    return '${a.summaryText} $quote ${a.comment}'.toLowerCase().contains(q);
  }

  List<_AnnRow> _rowsFor(ReaderController c) {
    final q = _query.trim().toLowerCase();
    final key = (c.mutationVersion, c.foreignAnnotations.length, _filter, q);
    if (_cacheKey == key) return _cachedRows;
    final items = c.annotations.where((a) => _match(a, q)).toList()
      ..sort((a, b) {
        final p = a.pageNumber.compareTo(b.pageNumber);
        return p != 0 ? p : a.bounds.top.compareTo(b.bounds.top);
      });
    final foreign = (_filter == _AnnFilter.all || _filter == _AnnFilter.foreign)
        ? c.foreignAnnotations.where((f) => q.isEmpty || f.contents.toLowerCase().contains(q)).toList()
        : const <ForeignAnnotation>[];
    final rows = <_AnnRow>[];
    for (var i = 0; i < items.length; i++) {
      if (i == 0 || items[i - 1].pageNumber != items[i].pageNumber) {
        rows.add(_AnnPageHeaderRow(items[i].pageNumber));
      }
      rows.add(_AnnMarkRow(items[i]));
    }
    if (foreign.isNotEmpty) {
      rows.add(const _AnnForeignSectionRow());
      for (final f in foreign) {
        rows.add(_AnnForeignMarkRow(f));
      }
    }
    _cacheKey = key;
    return _cachedRows = rows;
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.widget;
    final c = w.controller;
    final rows = _rowsFor(c);
    final empty = rows.isEmpty;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: TextField(
            onChanged: (v) => setState(() => _query = v),
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded, size: 19), hintText: '搜索批注与引用'),
          ),
        ),
        SizedBox(
          height: 34,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              for (final f in _AnnFilter.values)
                if (f != _AnnFilter.foreign || c.foreignAnnotations.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: _FilterChip(label: f.label, selected: _filter == f, onTap: () => setState(() => _filter = f)),
                  ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: empty
              ? const _Empty(icon: Icons.edit_note_rounded, title: '还没有批注', body: '用底部工具坞高亮文字、手写或添加便签，批注会自动汇总到这里，并可一键导出为 Markdown。')
              : ListView.builder(
                  controller: w.scrollController,
                  padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
                  itemCount: rows.length,
                  itemBuilder: (context, i) => switch (rows[i]) {
                    _AnnPageHeaderRow(:final page) => _PageHeader(page: page),
                    _AnnMarkRow(:final annotation) => _AnnotationCard(annotation: annotation, widget: w),
                    _AnnForeignSectionRow() => const SectionLabel('来自其他软件的批注'),
                    _AnnForeignMarkRow(:final annotation) => _ForeignCard(
                      annotation: annotation,
                      onTap: () => w.onJumpToPage(annotation.pageNumber),
                    ),
                  },
                ),
        ),
        if (c.annotations.isNotEmpty || c.foreignAnnotations.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 14),
            child: Row(
              children: [
                Expanded(child: PillButton(label: '导出 Markdown', icon: Icons.ios_share_rounded, onPressed: w.onExportMarkdown, expand: true)),
                const SizedBox(width: 10),
                PillButton(label: '复制', icon: Icons.copy_rounded, style: PillStyle.tonal, onPressed: w.onCopyMarkdown),
              ],
            ),
          ),
      ],
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return GestureDetector(
      onTap: onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: AnimatedContainer(
          duration: Motion.short,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: selected ? scheme.primary : context.colors.level(context.raisedSurfaceLevel),
            shape: const StadiumBorder(),
          ),
          child: Text(
            label,
            style: context.text.labelMedium?.copyWith(
              color: selected ? scheme.onPrimary : scheme.onSurface,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _PageHeader extends StatelessWidget {
  const _PageHeader({required this.page});

  final int page;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 12, 6, 6),
      child: Text('第 $page 页', style: context.text.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
    );
  }
}

class _AnnotationCard extends StatelessWidget {
  const _AnnotationCard({required this.annotation, required this.widget});

  final PdfAnnotation annotation;
  final ReaderPanelContent widget;

  @override
  Widget build(BuildContext context) {
    final a = annotation;
    final c = widget.controller;
    final scheme = context.scheme;
    final selected = c.selectedAnnotationId == a.id;
    final quote = a is TextMarkupAnnotation ? a.quotedText.trim() : '';
    final comment = switch (a) {
      StickyNoteAnnotation() => [a.title.trim(), a.content.trim()].where((s) => s.isNotEmpty).join('：'),
      TextBoxAnnotation() => a.text.trim(),
      _ => a.comment.trim(),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Dismissible(
        key: ValueKey('ann_${a.id}'),
        direction: context.isDesktop ? DismissDirection.none : DismissDirection.endToStart,
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 20),
          decoration: ShapeDecoration(color: context.colors.destructive, shape: Corners.shape(Corners.lg)),
          child: const Icon(Icons.delete_outline_rounded, color: Colors.white),
        ),
        onDismissed: (_) => _delete(context),
        child: Panel(
          radius: Corners.lg,
          padding: const EdgeInsets.fromLTRB(12, 11, 6, 11),
          selected: selected,
          onTap: () => widget.onOpenAnnotation(a),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 4,
                height: 38,
                margin: const EdgeInsets.only(top: 2, right: 10),
                decoration: ShapeDecoration(color: a.color, shape: const StadiumBorder()),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(a.icon, size: 15, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 6),
                        Text(a.typeLabel, style: context.text.labelMedium?.copyWith(fontWeight: FontWeight.w700, color: scheme.onSurface)),
                        const SizedBox(width: 6),
                        Text(_ago(a.updatedAt), style: context.text.labelSmall),
                      ],
                    ),
                    if (quote.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text('“$quote”', maxLines: 3, overflow: TextOverflow.ellipsis, style: context.text.bodyMedium?.copyWith(color: scheme.onSurface, height: 1.4)),
                    ],
                    if (comment.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(comment, maxLines: 4, overflow: TextOverflow.ellipsis, style: context.text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    ],
                    if (quote.isEmpty && comment.isEmpty)
                      Padding(padding: const EdgeInsets.only(top: 4), child: Text(a.summaryText, style: context.text.bodySmall)),
                  ],
                ),
              ),
              _CardMenu(annotation: a, widget: widget),
            ],
          ),
        ),
      ),
    );
  }

  void _delete(BuildContext context) {
    final removed = widget.controller.removeAnnotation(annotation.id);
    if (removed != null) {
      AppToast.show(context, '已删除批注', actionLabel: '撤销', onAction: widget.controller.undo, icon: Icons.delete_outline_rounded);
    }
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return '刚刚';
    if (d.inHours < 1) return '${d.inMinutes} 分钟前';
    if (d.inDays < 1) return '${d.inHours} 小时前';
    if (d.inDays < 30) return '${d.inDays} 天前';
    return '${t.year}-${t.month}-${t.day}';
  }
}

class _CardMenu extends StatelessWidget {
  const _CardMenu({required this.annotation, required this.widget});

  final PdfAnnotation annotation;
  final ReaderPanelContent widget;

  @override
  Widget build(BuildContext context) {
    return MenuIconButton(
      icon: Icons.more_horiz_rounded,
      label: '批注选项',
      compact: true,
      onMenu: (btnContext, [drag]) async {
        final v = await showGlassMenu<String>(
          context: btnContext,
          anchor: globalRectOf(btnContext),
          drag: drag,
          entries: const [
            MenuItem(value: 'go', label: '跳转到批注', icon: Icons.near_me_outlined),
            MenuItem(value: 'comment', label: '编辑批注内容', icon: Icons.edit_outlined),
            MenuDivider(),
            MenuItem(value: 'delete', label: '删除', icon: Icons.delete_outline_rounded, destructive: true),
          ],
        );
        if (!context.mounted) return;
        switch (v) {
          case 'go':
            widget.onOpenAnnotation(annotation);
          case 'comment':
            widget.onEditComment(annotation);
          case 'delete':
            widget.controller.removeAnnotation(annotation.id);
            AppToast.show(context, '已删除批注', actionLabel: '撤销', onAction: widget.controller.undo);
        }
      },
    );
  }
}

class _ForeignCard extends StatelessWidget {
  const _ForeignCard({required this.annotation, required this.onTap});

  final ForeignAnnotation annotation;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final f = annotation;
    final color = f.colorValue == null ? context.scheme.outline : Color(f.colorValue!);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Panel(
        radius: Corners.lg,
        padding: const EdgeInsets.all(12),
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(width: 4, height: 34, margin: const EdgeInsets.only(right: 10), decoration: ShapeDecoration(color: color, shape: const StadiumBorder())),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${f.typeLabel} · 第 ${f.pageNumber} 页${f.author.isNotEmpty ? ' · ${f.author}' : ''}', style: context.text.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
                  if (f.contents.trim().isNotEmpty)
                    Padding(padding: const EdgeInsets.only(top: 4), child: Text(f.contents.trim(), maxLines: 4, overflow: TextOverflow.ellipsis, style: context.text.bodySmall)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BookmarkList extends StatelessWidget {
  const _BookmarkList({required this.widget});

  final ReaderPanelContent widget;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final marked = c.isPageBookmarked(c.currentPage);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: PillButton(
            label: marked ? '移除第 ${c.currentPage} 页书签' : '为第 ${c.currentPage} 页添加书签',
            icon: marked ? Icons.bookmark_remove_outlined : Icons.bookmark_add_outlined,
            style: PillStyle.tonal,
            expand: true,
            onPressed: () => c.toggleBookmark(c.currentPage),
          ),
        ),
        Expanded(
          child: c.bookmarks.isEmpty
              ? _Empty(
                  icon: Icons.bookmarks_outlined,
                  title: '还没有书签',
                  body: '按 ${AppShortcuts.label(context, 'B')} 或点顶部的书签按钮，把重要的页面收藏起来。',
                )
              : ListView(
                  controller: widget.scrollController,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  children: [
                    GroupedSection(
                      children: [
                        for (final b in c.bookmarks)
                          GroupRow(
                            icon: Icons.bookmark_rounded,
                            iconColor: context.scheme.primary,
                            title: b.title,
                            subtitle: '第 ${b.pageNumber} 页',
                            onTap: () => widget.onJumpToPage(b.pageNumber),
                            trailing: MenuIconButton(icon: Icons.more_horiz_rounded, label: '书签选项', compact: true, onMenu: (btn, [drag]) => _menu(btn, b, drag)),
                          ),
                      ],
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Future<void> _menu(BuildContext context, DocumentBookmark b, [GlassMenuDrag? drag]) async {
    final v = await showGlassMenu<String>(
      context: context,
      anchor: globalRectOf(context),
      drag: drag,
      entries: const [
        MenuItem(value: 'rename', label: '重命名', icon: Icons.edit_outlined),
        MenuItem(value: 'delete', label: '删除', icon: Icons.delete_outline_rounded, destructive: true),
      ],
    );
    if (!context.mounted) return;
    if (v == 'delete') widget.controller.removeBookmark(b.id);
    if (v == 'rename') {
      final ctrl = TextEditingController(text: b.title);
      final ok = await showAppAlert<bool>(
        context: context,
        title: '重命名书签',
        content: TextField(
          controller: ctrl,
          autofocus: true,
          onSubmitted: (_) => Navigator.of(context, rootNavigator: true).pop(true),
        ),
        actions: const [AlertAction('取消', false), AlertAction('保存', true, preferred: true)],
      );
      if (ok == true) widget.controller.renameBookmark(b.id, ctrl.text);
    }
  }
}

class _SearchResults extends StatelessWidget {
  const _SearchResults({required this.widget});

  final ReaderPanelContent widget;

  @override
  Widget build(BuildContext context) {
    final s = widget.searcher;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final matches = s.matches;
        if (matches.isEmpty) {
          return _Empty(
            icon: Icons.manage_search_rounded,
            title: s.isSearching ? '正在搜索…' : '全文搜索',
            body: s.isSearching
                ? '已找到 ${matches.length} 处'
                : '点顶部的搜索按钮或按 ${AppShortcuts.label(context, 'F')} 输入关键词，结果会列在这里。',
          );
        }
        return ListView.builder(
          controller: widget.scrollController,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
          itemCount: matches.length,
          itemBuilder: (context, i) {
            final m = matches[i];
            final text = m.pageText.fullText;
            final start = (m.start - 28).clamp(0, text.length);
            final end = (m.end + 40).clamp(0, text.length);
            final current = s.currentIndex == i;
            final scheme = context.scheme;
            return Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Panel(
                radius: Corners.md,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                selected: current,
                onTap: () {
                  final select = widget.onSearchResult;
                  if (select != null) {
                    select(i);
                  } else {
                    s.goToMatchOfIndex(i);
                  }
                },
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('第 ${m.pageNumber} 页', style: context.text.labelSmall?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 3),
                    Text.rich(
                      TextSpan(
                        style: context.text.bodySmall?.copyWith(color: scheme.onSurface),
                        children: [
                          TextSpan(text: '${start > 0 ? '…' : ''}${text.substring(start, m.start).replaceAll('\n', ' ')}'),
                          TextSpan(
                            text: text.substring(m.start, m.end),
                            style: TextStyle(
                              backgroundColor: const Color(0xFFFFD43B).withValues(alpha: 0.6),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          TextSpan(
                            text: '${text.substring(m.end, end).replaceAll('\n', ' ')}${end < text.length ? '…' : ''}',
                          ),
                        ],
                      ),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}
