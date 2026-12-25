import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../design/colors.dart';
import '../design/controls.dart';
import '../design/glass.dart';
import '../design/motion.dart';
import '../design/overlays.dart';
import '../design/route_motion.dart';
import '../design/shapes.dart';
import '../design/shortcuts.dart';
import '../design/surface.dart';
import '../design/tokens.dart';
import '../models/document_session.dart';
import '../models/preferences.dart';
import '../services/system_share.dart';
import '../state/app_controller.dart';
import 'large_title.dart';

/// The library, laid out like a dashboard: continue reading, activity and
/// annotation stats, then every document as a cover card.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.app});

  final AppController app;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  String _query = '';
  LibraryFilter _filter = LibraryFilter.all;
  final _search = TextEditingController();

  AppController get app => widget.app;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _open(RecentDocument doc, {Rect? origin}) async {
    final exists = await File(doc.path).exists();
    if (!exists) {
      if (doc.isSample) {
        await app.openSamplePdf(origin: origin);
        return;
      }
      if (!mounted) return;
      final choice = await showAppAlert<String>(
        context: context,
        title: '找不到文件',
        message: '“${doc.title}”可能已被移动或删除。\n${doc.path}',
        actions: const [
          AlertAction('保留', 'keep'),
          AlertAction('重新定位…', 'relocate', preferred: true),
          AlertAction('从书架移除', 'remove', destructive: true),
        ],
      );
      if (!mounted) return;
      if (choice == 'remove') {
        await app.removeRecent(doc.path);
      } else if (choice == 'relocate') {
        await _relocate(doc, openAfter: true, origin: origin);
      }
      return;
    }
    try {
      await app.openDocument(doc.path, customTitle: doc.title, isSample: doc.isSample, origin: origin);
    } catch (e) {
      if (mounted) AppToast.show(context, '打开失败：$e', kind: ToastKind.error);
    }
  }

  Future<void> _relocate(RecentDocument doc, {bool openAfter = false, Rect? origin}) async {
    final picked = await FilePicker.pickFile(
      dialogTitle: '重新定位“${doc.title}”',
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );
    final nextPath = picked?.path;
    if (picked == null || nextPath == null || nextPath.isEmpty || !mounted) return;
    final resolvedPath = Platform.isAndroid ? await app.importPickedPdf(nextPath) : nextPath;
    if (!mounted) return;
    final ok = await app.relocateRecent(doc.path, resolvedPath);
    if (!mounted) return;
    if (!ok) {
      AppToast.show(context, '无法重新定位：目标文件无效或已在书架中', kind: ToastKind.warning);
      return;
    }
    AppToast.show(context, '已重新关联文件，书签与本地批注已保留', kind: ToastKind.success);
    if (openAfter) {
      final updated = app.recentDocuments.where((d) => p.equals(d.path, p.normalize(resolvedPath))).firstOrNull;
      if (updated != null) {
        await app.openDocument(updated.path, customTitle: updated.title, isSample: updated.isSample, origin: origin);
      }
    }
  }

  Future<void> _pick(BuildContext from) async {
    try {
      await app.pickAndOpenPdf(origin: globalRectOf(from));
    } catch (e) {
      if (mounted) AppToast.show(context, '打开失败：$e', kind: ToastKind.error);
    }
  }

  Future<void> _share(RecentDocument doc, Rect origin) async {
    if (!await File(doc.path).exists()) {
      if (mounted) AppToast.show(context, '找不到文件，可能已被移动或删除', kind: ToastKind.warning);
      return;
    }
    final prepared = await app.prepareShareablePdf(doc.path, title: doc.title);
    if (!mounted) return;
    if (prepared.usedFallback) {
      final proceed = await showAppAlert<bool>(
        context: context,
        title: '无法生成带最新批注的副本',
        message: '原因：${prepared.error ?? '未知错误'}\n是否改为分享原始 PDF 文件？',
        actions: const [AlertAction('取消', false), AlertAction('分享原文件', true, preferred: true)],
      );
      if (proceed != true || !mounted) return;
    }
    final ok = await SystemShare.file(prepared.path, title: doc.title, origin: origin);
    if (!ok && mounted) AppToast.show(context, '无法打开系统分享', kind: ToastKind.error);
  }

  Future<void> _docMenu(BuildContext anchor, RecentDocument doc, [GlassMenuDrag? drag]) async {
    final anchorRect = globalRectOf(anchor);
    // Asked off the UI thread, and not waited on for long: a file on a
    // sleeping network drive can take seconds to answer (it is then offered
    // as present).
    final missing = !doc.isSample &&
        !await File(doc.path).exists().timeout(const Duration(milliseconds: 150), onTimeout: () => true);
    if (!anchor.mounted) return;
    final v = await showGlassMenu<String>(
      context: anchor,
      anchor: anchorRect,
      drag: drag,
      entries: [
        const MenuItem(value: 'open', label: '打开', icon: Icons.menu_book_rounded),
        if (missing) const MenuItem(value: 'relocate', label: '重新定位文件…', icon: Icons.find_replace_rounded),
        MenuItem(value: 'pin', label: doc.pinned ? '取消置顶' : '置顶', icon: doc.pinned ? Icons.push_pin : Icons.push_pin_outlined),
        const MenuItem(value: 'rename', label: '重命名…', icon: Icons.drive_file_rename_outline_rounded),
        const MenuItem(value: 'share', label: '分享…', icon: Icons.ios_share_rounded),
        if (AppController.canRevealFiles)
          const MenuItem(value: 'reveal', label: '打开文件所在位置', icon: Icons.folder_open_outlined),
        const MenuDivider(),
        const MenuItem(value: 'remove', label: '从书架移除', icon: Icons.remove_circle_outline_rounded, destructive: true),
      ],
    );
    if (!mounted) return;
    switch (v) {
      case 'open':
        await _open(doc, origin: anchorRect);
      case 'relocate':
        await _relocate(doc, origin: anchorRect);
      case 'pin':
        await app.togglePinRecent(doc.path);
      case 'rename':
        final ctrl = TextEditingController(text: doc.title);
        try {
          final ok = await showAppAlert<bool>(
            context: context,
            title: '重命名',
            message: '只修改书架中显示的名称，不会改动文件。',
            content: TextField(
              controller: ctrl,
              autofocus: true,
              onSubmitted: (_) => Navigator.of(context, rootNavigator: true).pop(true),
            ),
            actions: const [AlertAction('取消', false), AlertAction('保存', true, preferred: true)],
          );
          if (ok == true) await app.renameRecent(doc.path, ctrl.text);
        } finally {
          ctrl.dispose();
        }
      case 'share':
        await _share(doc, anchorRect);
      case 'reveal':
        if (!await app.revealInFolder(doc.path) && mounted) {
          AppToast.show(context, '找不到文件所在的文件夹，文件可能已被移动或删除', kind: ToastKind.warning);
        }
      case 'remove':
        final removed = await app.removeRecent(doc.path);
        if (removed != null && mounted) {
          AppToast.show(context, '已从书架移除', actionLabel: '撤销', onAction: () => app.restoreRecent(removed));
        }
    }
  }

  late final Listenable _changes = Listenable.merge([app.shelf, app.workspace, app.settings]);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _changes,
      builder: (context, _) {
        final compact = context.isCompact;
        final margin = Insets.page(context);
        final docs = app.libraryView(query: _query, filter: _filter);
        final all = app.recentDocuments;
        final hero = all.where((d) => !d.finished).firstOrNull ?? all.firstOrNull;
        final totalAnnotations = all.fold<int>(0, (s, d) => s + d.annotationCount);
        final annotatedDocs = all.where((d) => d.annotationCount > 0).length;

        final headerHeight = context.isDesktop ? 40.0 : 44.0;
        return ArrivalCacheExtentBuilder(
          builder: (context, cacheExtent) => LargeTitleScrollView(
          cacheExtent: cacheExtent,
          title: '书架',
          subtitle: _greeting(),
          actions: [
            if (!compact)
              SizedBox(
                width: 260,
                height: headerHeight,
                child: _SearchField(
                  key: const ValueKey('library-search-field'),
                  controller: _search,
                  height: headerHeight,
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
            Builder(
              builder: (b) => GlassActionButton(
                key: const ValueKey('library-open-pdf-button'),
                icon: Icons.add_rounded,
                label: compact ? null : '打开 PDF',
                prominent: true,
                tooltip: '打开 PDF (${AppShortcuts.label(context, 'O')})',
                onPressed: () => _pick(b),
              ),
            ),
          ],
          slivers: [
            if (compact)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(margin, 0, margin, 12),
                sliver: SliverToBoxAdapter(child: _SearchField(controller: _search, onChanged: (v) => setState(() => _query = v))),
              ),
            if (app.openTabs.isNotEmpty && _query.isEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(margin, 0, margin, 14),
                sliver: SliverToBoxAdapter(child: _OpenDocsStrip(app: app)),
              ),
            if (hero != null && _query.isEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(margin, 4, margin, 0),
                sliver: SliverToBoxAdapter(
                  child: SpringEntrance(
                    child: _DashboardGrid(
                      compact: compact,
                      hero: _ContinueCard(app: app, doc: hero, onOpen: (r) => _open(hero, origin: r)),
                      stats: [
                        _StatCard(
                          icon: Icons.edit_note_rounded,
                          title: '批注',
                          value: '$totalAnnotations',
                          unit: '条',
                          footer: annotatedDocs == 0 ? '还没有批注' : '分布在 $annotatedDocs 份文档',
                          onTap: () => app.showPage(ShellPage.annotations),
                        ),
                        _ActivityCard(values: app.recentActivity(), today: app.pagesToday),
                      ],
                    ),
                  ),
                ),
              ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(margin, 22, margin, 10),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: [
                    Text('全部文档', style: context.text.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(width: 8),
                    StatusChip(label: '${all.length}'),
                    const Spacer(),
                    MenuIconButton(
                        label: '排序：${app.prefs.librarySort.label}',
                        icon: Icons.swap_vert_rounded,
                        onMenu: (b, [drag]) async {
                          final v = await showGlassMenu<LibrarySort>(
                            context: b,
                            anchor: globalRectOf(b),
                            drag: drag,
                            entries: [
                              const MenuSection('排序方式'),
                              for (final s in LibrarySort.values) MenuItem(value: s, label: s.label, checked: app.prefs.librarySort == s),
                            ],
                          );
                          if (v != null) await app.updatePrefs((p) => p.copyWith(librarySort: v));
                        },
                    ),
                    IconButton(
                      tooltip: app.prefs.libraryGrid ? '列表视图' : '网格视图',
                      icon: Icon(app.prefs.libraryGrid ? Icons.view_list_rounded : Icons.grid_view_rounded),
                      onPressed: () => app.updatePrefs((p) => p.copyWith(libraryGrid: !p.libraryGrid)),
                    ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(margin, 0, margin, 14),
              sliver: SliverToBoxAdapter(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SizedBox(
                    width: compact ? double.infinity : 420,
                    child: SegmentedControl<LibraryFilter>(
                      segments: [for (final f in LibraryFilter.values) Segment(f, f.label)],
                      selected: _filter,
                      onChanged: (f) => setState(() => _filter = f),
                    ),
                  ),
                ),
              ),
            ),
            if (docs.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _EmptyLibrary(
                  filtered: _query.isNotEmpty || _filter != LibraryFilter.all,
                  onOpen: () => app.pickAndOpenPdf(),
                  onSample: () => app.openSamplePdf(),
                ),
              )
            else if (app.prefs.libraryGrid)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(margin, 0, margin, 140),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: compact ? 200 : 220,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 14,
                    childAspectRatio: 0.58,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => _DocCard(
                      key: ValueKey(docs[i].path),
                      app: app,
                      doc: docs[i],
                      onOpen: (r) => _open(docs[i], origin: r),
                      onMenu: (b, [drag]) => _docMenu(b, docs[i], drag),
                    ),
                    childCount: docs.length,
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(margin, 0, margin, 140),
                sliver: SliverList.separated(
                  itemCount: docs.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, i) => _DocRow(
                    key: ValueKey(docs[i].path),
                    app: app,
                    doc: docs[i],
                    onOpen: (r) => _open(docs[i], origin: r),
                    onMenu: (b, [drag]) => _docMenu(b, docs[i], drag),
                  ),
                ),
              ),
          ],
          ),
        );
      },
    );
  }

  String _greeting() {
    final h = DateTime.now().hour;
    final part = h < 6 ? '夜深了' : h < 11 ? '早上好' : h < 14 ? '中午好' : h < 18 ? '下午好' : '晚上好';
    final today = app.pagesToday;
    return today > 0 ? '$part，今天已读 $today 页' : '$part，今天想读点什么？';
  }
}

/// Documents still open in the background, one tap away.
class _OpenDocsStrip extends StatelessWidget {
  const _OpenDocsStrip({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          Center(child: Text('正在阅读', style: context.text.labelLarge?.copyWith(color: scheme.onSurfaceVariant))),
          const SizedBox(width: 10),
          for (final tab in app.openTabs)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Builder(
                builder: (chip) => ElasticPress(
                  onTap: () {
                    app.launchOrigin.value = globalRectOf(chip);
                    app.switchTab(tab.id);
                  },
                  pressedScale: 1.05,
                  builder: (context, press) => LiquidGlass(
                    borderRadius: 20,
                    variant: GlassVariant.regular,
                    shadow: GlassShadow.button,
                    brightness: 1 + 0.14 * press.clamp(0.0, 1.2),
                    child: SizedBox(
                      height: 40,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12, right: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.description_rounded, size: 17, color: scheme.primary),
                            const SizedBox(width: 7),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 200),
                              child: Text(p.basenameWithoutExtension(tab.title), maxLines: 1, overflow: TextOverflow.ellipsis, style: context.text.labelLarge),
                            ),
                            IconButton(
                              tooltip: '关闭',
                              visualDensity: VisualDensity.compact,
                              iconSize: 16,
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () => app.closeTab(tab.id),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({super.key, required this.controller, required this.onChanged, this.height});

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final h = height ?? (context.isDesktop ? 40.0 : 44.0);
    return SizedBox(
      height: h,
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        maxLines: 1,
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          hintText: '搜索书架',
          prefixIcon: const Icon(Icons.search_rounded, size: 19),
          prefixIconConstraints: BoxConstraints(minWidth: h, minHeight: h),
          constraints: BoxConstraints.tightFor(height: h),
          contentPadding: const EdgeInsets.only(right: 14),
          fillColor: context.colors.level(context.raisedSurfaceLevel),
          border: OutlineInputBorder(borderRadius: Corners.all(Corners.pill), borderSide: BorderSide.none),
          enabledBorder: OutlineInputBorder(borderRadius: Corners.all(Corners.pill), borderSide: BorderSide.none),
          focusedBorder: OutlineInputBorder(borderRadius: Corners.all(Corners.pill), borderSide: BorderSide(color: context.scheme.primary, width: 2)),
        ),
      ),
    );
  }
}

class _DashboardGrid extends StatelessWidget {
  const _DashboardGrid({required this.compact, required this.hero, required this.stats});

  final bool compact;
  final Widget hero;
  final List<Widget> stats;

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return Column(
        children: [
          hero,
          const SizedBox(height: Insets.gap),
          SizedBox(
            height: 148,
            child: Row(
              children: [
                for (var i = 0; i < stats.length; i++) ...[
                  if (i > 0) const SizedBox(width: Insets.gap),
                  Expanded(child: stats[i]),
                ],
              ],
            ),
          ),
        ],
      );
    }
    return SizedBox(
      height: 216,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(flex: 7, child: hero),
          for (final s in stats) ...[const SizedBox(width: Insets.gap), Expanded(flex: 3, child: s)],
        ],
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.app, required this.doc, this.width = 160, this.radius = 12});

  final AppController app;
  final RecentDocument doc;
  final double width;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return ClipRSuperellipse(
      borderRadius: Corners.all(radius),
      child: ColoredBox(
        color: Colors.white,
        child: LayoutBuilder(
          builder: (context, limits) {
            // Decoded at the size it is shown, not the rendered PNG's.
            final shown = limits.maxWidth.isFinite ? limits.maxWidth : width;
            final decode = (shown * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(1, (width * 2).round());
            final known = app.thumbnails.peek(doc.path, page: 1, width: width * 2);
            return FutureBuilder<File?>(
              // A cover already made shows at once (no fade from the
              // placeholder as cards scroll back into view).
              initialData: known,
              future: app.thumbnails.cover(doc.path, page: 1, width: width * 2),
              builder: (context, snap) {
                final file = snap.data;
                return AnimatedSwitcher(
                  duration: Motion.medium,
                  child: file == null
                      ? Container(
                          key: const ValueKey('placeholder'),
                          color: context.colors.inset,
                          alignment: Alignment.center,
                          child: Icon(doc.isSample ? Icons.auto_awesome_rounded : Icons.picture_as_pdf_rounded, color: context.scheme.onSurfaceVariant.withValues(alpha: 0.6)),
                        )
                      : Image.file(
                          file,
                          key: ValueKey(file.path),
                          fit: BoxFit.cover,
                          alignment: Alignment.topCenter,
                          width: double.infinity,
                          height: double.infinity,
                          cacheWidth: decode,
                          gaplessPlayback: true,
                        ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({required this.app, required this.doc, required this.onOpen});

  final AppController app;
  final RecentDocument doc;
  final ValueChanged<Rect> onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final compact = context.isCompact;
    final progress = doc.progress;
    return Builder(
      builder: (cardContext) => Panel(
        liquid: true,
        shadow: true,
        padding: EdgeInsets.zero,
        onTap: () => onOpen(globalRectOf(cardContext)),
        child: SizedBox(
          height: compact ? 196 : null,
          child: Stack(
            children: [
              // Soft accent blob behind the action, as on FlClash's status card.
              Positioned(
                right: compact ? -60 : -30,
                top: -50,
                width: 260,
                height: 260,
                child: IgnorePointer(
                  child: CustomPaint(painter: _BlobBackdrop(color: scheme.primary.withValues(alpha: context.colors.isDark ? 0.16 : 0.10))),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(18),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AspectRatio(aspectRatio: 0.72, child: _Cover(app: app, doc: doc, width: 120)),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.auto_stories_outlined, size: 16, color: scheme.onSurfaceVariant),
                              const SizedBox(width: 6),
                              Text('继续阅读', style: context.text.labelLarge),
                              const SizedBox(width: 8),
                              StatusChip(
                                label: doc.finished ? '已读完' : (doc.pageCount > 0 ? '阅读中' : '未开始'),
                                tone: doc.finished ? StatusTone.success : StatusTone.success,
                                dot: !doc.finished,
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            p.basenameWithoutExtension(doc.title),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: (compact ? context.text.titleLarge : context.text.headlineSmall)?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            [
                              if (doc.pageCount > 0) '第 ${doc.lastPage} / ${doc.pageCount} 页',
                              _ago(doc.lastOpenedAt),
                              if (doc.annotationCount > 0) '${doc.annotationCount} 条批注',
                            ].join(' · '),
                            style: context.text.bodySmall,
                          ),
                          const Spacer(),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('${(progress * 100).round()}%', style: TypeRamp.numeral.copyWith(color: scheme.onSurface)),
                                    const SizedBox(height: 4),
                                    WavyProgress(value: math.max(progress, 0.02)),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 16),
                              CookieButton(
                                icon: Icons.play_arrow_rounded,
                                size: compact ? 62 : 74,
                                tooltip: '继续阅读',
                                onPressed: () => onOpen(globalRectOf(cardContext)),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BlobBackdrop extends CustomPainter {
  _BlobBackdrop({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(blobPath(size, BlobSpec.clover4, rotation: 0.4), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_BlobBackdrop old) => old.color != color;
}

class _StatCard extends StatelessWidget {
  const _StatCard({required this.icon, required this.title, required this.value, required this.unit, required this.footer, this.onTap});

  final IconData icon;
  final String title;
  final String value;
  final String unit;
  final String footer;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Panel(
      liquid: true,
      shadow: true,
      alwaysInteractive: true,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text(title, style: context.text.labelLarge),
              const Spacer(),
              if (onTap != null) Icon(Icons.chevron_right_rounded, size: 18, color: scheme.onSurfaceVariant),
            ],
          ),
          const Spacer(),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(value, style: TypeRamp.numeral.copyWith(color: scheme.onSurface)),
              const SizedBox(width: 4),
              Text(unit, style: context.text.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ),
          const SizedBox(height: 4),
          Text(footer, style: context.text.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

class _ActivityCard extends StatelessWidget {
  const _ActivityCard({required this.values, required this.today});

  final List<int> values;
  final int today;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final week = values.fold<int>(0, (s, v) => s + v);
    return Panel(
      liquid: true,
      shadow: true,
      alwaysInteractive: true,
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.insights_rounded, size: 17, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text('本周阅读', style: context.text.labelLarge),
              const Spacer(),
              Text('今天 $today 页', style: context.text.labelSmall),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text('$week', style: TypeRamp.numeral.copyWith(color: scheme.onSurface)),
              const SizedBox(width: 4),
              Text('页', style: context.text.labelLarge?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ),
          const Spacer(),
          Sparkline(values: [for (final v in values) v.toDouble()], height: 48),
        ],
      ),
    );
  }
}

class _DocCard extends StatelessWidget {
  const _DocCard({super.key, required this.app, required this.doc, required this.onOpen, required this.onMenu});

  final AppController app;
  final RecentDocument doc;
  final ValueChanged<Rect> onOpen;
  final GlassMenuOpener onMenu;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Builder(
      builder: (cardContext) => MenuHoldGesture(
        onStart: (drag) => onMenu(cardContext, drag),
        child: Panel(
          liquid: true,
          padding: const EdgeInsets.all(10),
          radius: Corners.xl,
          onTap: () => onOpen(globalRectOf(cardContext)),
          onSecondaryTapUp: (_) => onMenu(cardContext),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: _Cover(app: app, doc: doc, width: 200, radius: 14),
                    ),
                    if (doc.pinned)
                      Positioned(
                        top: 6,
                        right: 6,
                        child: Container(
                          padding: const EdgeInsets.all(5),
                          decoration: ShapeDecoration(color: scheme.primary, shape: const CircleBorder()),
                          child: Icon(Icons.push_pin, size: 12, color: scheme.onPrimary),
                        ),
                      ),
                    if (doc.annotationCount > 0)
                      Positioned(
                        left: 6,
                        bottom: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                          decoration: ShapeDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            shape: const StadiumBorder(),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.edit_note_rounded, size: 13, color: Colors.white),
                              const SizedBox(width: 3),
                              Text(
                                '${doc.annotationCount}',
                                style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Text(
                  p.basenameWithoutExtension(doc.title),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700, height: 1.25),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      doc.pageCount > 0
                          ? '${(doc.progress * 100).round()}% · ${doc.pageCount} 页'
                          : _ago(doc.lastOpenedAt),
                      style: context.text.labelSmall,
                    ),
                  ),
                  MenuIconButton(icon: Icons.more_horiz_rounded, label: '文档操作', onMenu: onMenu, compact: true),
                ],
              ),
              const SizedBox(height: 4),
              WavyProgress(value: doc.pageCount > 0 ? math.max(doc.progress, 0.02) : 0.0, animate: false, height: 10),
            ],
          ),
        ),
      ),
    );
  }
}

class _DocRow extends StatelessWidget {
  const _DocRow({super.key, required this.app, required this.doc, required this.onOpen, required this.onMenu});

  final AppController app;
  final RecentDocument doc;
  final ValueChanged<Rect> onOpen;
  final GlassMenuOpener onMenu;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return Builder(
      builder: (rowContext) => MenuHoldGesture(
        onStart: (drag) => onMenu(rowContext, drag),
        child: Panel(
          liquid: true,
          padding: const EdgeInsets.all(10),
          radius: Corners.lg,
          onTap: () => onOpen(globalRectOf(rowContext)),
          onSecondaryTapUp: (_) => onMenu(rowContext),
          child: Row(
            children: [
              SizedBox(
                width: 46,
                height: 60,
                child: _Cover(app: app, doc: doc, width: 80, radius: 8),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (doc.pinned) ...[
                          Icon(Icons.push_pin, size: 13, color: scheme.primary),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: Text(
                            p.basenameWithoutExtension(doc.title),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (doc.pageCount > 0) '第 ${doc.lastPage}/${doc.pageCount} 页',
                        if (doc.annotationCount > 0) '${doc.annotationCount} 条批注',
                        _ago(doc.lastOpenedAt),
                        if (doc.fileSizeBytes > 0) _size(doc.fileSizeBytes),
                      ].join(' · '),
                      style: context.text.labelSmall,
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: 220,
                      child: WavyProgress(
                        value: doc.pageCount > 0 ? math.max(doc.progress, 0.02) : 0.0,
                        animate: false,
                        height: 10,
                      ),
                    ),
                  ],
                ),
              ),
              MenuIconButton(icon: Icons.more_horiz_rounded, label: '文档操作', onMenu: onMenu),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary({required this.filtered, required this.onOpen, required this.onSample});

  final bool filtered;
  final VoidCallback onOpen;
  final VoidCallback onSample;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 140),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const MorphLoader(size: 72),
            const SizedBox(height: 18),
            Text(filtered ? '没有符合条件的文档' : '书架还是空的', style: context.text.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text(filtered ? '换个关键词或筛选条件试试。' : '打开一份 PDF，或者先用内置的上手指南试试全部工具。', textAlign: TextAlign.center, style: context.text.bodySmall),
            if (!filtered) ...[
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  PillButton(label: '打开 PDF', icon: Icons.add_rounded, onPressed: onOpen),
                  PillButton(label: '上手指南', icon: Icons.auto_awesome_rounded, style: PillStyle.tonal, onPressed: onSample),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return '刚刚';
  if (d.inHours < 1) return '${d.inMinutes} 分钟前';
  if (d.inDays < 1) return '${d.inHours} 小时前';
  if (d.inDays < 7) return '${d.inDays} 天前';
  return '${t.month} 月 ${t.day} 日';
}

String _size(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// Exposed for tests.
@visibleForTesting
String formatAgo(DateTime t) => _ago(t);

/// Delay helper used by staggered entrances.
Future<void> settle() => Future<void>.delayed(Motion.short);
