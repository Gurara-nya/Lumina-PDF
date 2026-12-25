import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart' hide PdfAnnotation;

import '../../design/colors.dart';
import '../../design/controls.dart';
import '../../design/glass.dart';
import '../../design/motion.dart';
import '../../design/scrolling_title.dart';
import '../../design/shortcuts.dart';
import '../../design/tokens.dart';
import '../../state/reader_controller.dart';

/// Floating top bar of the reader: glass buttons around a title capsule that
/// morphs into a search field.
class ReaderTopBar extends StatelessWidget {
  const ReaderTopBar({
    super.key,
    required this.controller,
    required this.title,
    required this.compact,
    required this.searcher,
    required this.onBack,
    required this.onShowResults,
    required this.onTogglePanel,
    required this.onJumpPage,
    required this.onMore,
    required this.onDocuments,
    this.onToggleTools,
    this.openCount = 1,
    this.companion = false,
    this.backLabel = '返回书架',
  });

  final ReaderController controller;
  final String title;
  final bool compact;
  final PdfTextSearcher searcher;
  final VoidCallback onBack;
  final VoidCallback onShowResults;
  final VoidCallback onTogglePanel;
  final VoidCallback onJumpPage;
  final GlassMenuOpener onMore;
  final GlassMenuOpener onDocuments;

  /// Brings out or puts away the annotation tools (shown where there is room;
  /// narrow windows reach them from the More menu and the keyboard).
  final VoidCallback? onToggleTools;
  final int openCount;
  final bool companion;

  /// Where the back button returns to, for its tooltip.
  final String backLabel;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = controller;
        final s = context.barButtonSize;
        final searching = c.searchActive;
        final marked = c.isPageBookmarked(c.currentPage);
        return LayoutBuilder(
          builder: (context, limits) {
            final narrow = limits.maxWidth < 480;
            final titleOnly = limits.maxWidth < s * 4 + 38;
            final showPanelButton = limits.maxWidth >= s * 5 + 100;
            final showTools = onToggleTools != null && limits.maxWidth >= s * 7 + 140;
            final showTabs = openCount > 1 && (!compact || limits.maxWidth >= s * 6 + 130);
            final gap = titleOnly
                ? 4.0
                : narrow
                ? 5.0
                : 9.0;
            final left = titleOnly
                ? GlassButton(icon: Icons.arrow_back_ios_new_rounded, size: s, tooltip: backLabel, onPressed: onBack)
                : GlassActionRow(
                    size: s,
                    items: [
                      GlassGroupItem(icon: Icons.arrow_back_ios_new_rounded, tooltip: backLabel, onPressed: onBack),
                      if (showPanelButton)
                        GlassGroupItem(
                          icon: c.panelOpen ? Icons.view_sidebar_rounded : Icons.view_sidebar_outlined,
                          tooltip: companion ? (c.panel == ReaderPanel.pages ? '旁屏显示批注' : '旁屏显示缩略图') : '目录 · 批注 · 书签',
                          selected: c.panelOpen,
                          badge: c.annotationCount,
                          onPressed: onTogglePanel,
                        ),
                      if (showTools)
                        GlassGroupItem(
                          icon: Icons.draw_outlined,
                          activeIcon: Icons.draw_rounded,
                          tooltip: c.toolsOpen ? '收起批注工具 (Esc)' : '批注工具：钢笔、荧光笔、图形、便签… (P)',
                          selected: c.toolsOpen,
                          onPressed: onToggleTools,
                        ),
                      if (showTabs)
                        GlassGroupItem(
                          icon: Icons.filter_none_rounded,
                          tooltip: '打开的文档 (${AppShortcuts.isApple(context) ? '⌃Tab' : 'Ctrl+Tab'} 切换)',
                          badge: openCount > 1 ? openCount : null,
                          onMenu: onDocuments,
                        ),
                    ],
                  );
            final right = GlassButton(icon: Icons.more_horiz_rounded, size: s, tooltip: '更多', onMenu: onMore);
            Widget slot(Widget child, double fraction, Alignment alignment) => IgnorePointer(
              ignoring: fraction < .8,
              child: ExcludeSemantics(
                excluding: fraction < .8,
                child: Align(
                  alignment: alignment,
                  widthFactor: fraction,
                  child: Transform.scale(
                    alignment: alignment,
                    scale: fraction,
                    child: Opacity(opacity: fraction, child: child),
                  ),
                ),
              ),
            );
            return TweenAnimationBuilder<double>(
              tween: Tween(end: narrow && searching ? 0.0 : 1.0),
              duration: Motion.reduced(context) ? Duration.zero : const Duration(milliseconds: 220),
              curve: Curves.easeInOutCubic,
              child: GlassSearchMorph(
                open: searching,
                size: s,
                expandedSlotWidth: narrow ? limits.maxWidth : null,
                leadingAlignment: compact ? Alignment.centerLeft : Alignment.center,
                leading: _TitleCapsule(
                  controller: c,
                  title: title,
                  height: s,
                  onTap: onJumpPage,
                  scrolling: !searching,
                ),
                items: titleOnly
                    ? const []
                    : [
                        GlassGroupItem(
                          icon: Icons.search_rounded,
                          tooltip: '搜索 (${AppShortcuts.label(context, 'F')})',
                          onPressed: () => c.setSearchActive(true),
                        ),
                        GlassGroupItem(
                          icon: Icons.bookmark_border_rounded,
                          activeIcon: Icons.bookmark_rounded,
                          selected: marked,
                          tooltip: '${marked ? '移除书签' : '添加书签'} (${AppShortcuts.label(context, 'B')})',
                          onPressed: () => c.toggleBookmark(c.currentPage),
                        ),
                      ],
                field: ReaderSearchControls(
                  searcher: searcher,
                  height: s,
                  active: searching,
                  focusRequest: c.searchFocusRequests,
                  onClose: () {
                    searcher.resetTextSearch();
                    c.setSearchActive(false);
                  },
                  onShowResults: onShowResults,
                ),
              ),
              builder: (context, fraction, morph) => Row(
                children: [
                  slot(left, fraction, Alignment.centerLeft),
                  SizedBox(width: gap * fraction),
                  Expanded(child: morph!),
                  SizedBox(width: gap * fraction),
                  slot(right, fraction, Alignment.centerRight),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _TitleCapsule extends StatelessWidget {
  const _TitleCapsule({
    required this.controller,
    required this.title,
    required this.height,
    required this.onTap,
    required this.scrolling,
  });
  final ReaderController controller;
  final String title;
  final double height;
  final VoidCallback onTap;
  final bool scrolling;

  @override
  Widget build(BuildContext context) {
    final state = controller.syncState, colors = context.colors, scheme = context.scheme;
    final color = switch (state) {
      PdfSyncState.synced => colors.success,
      PdfSyncState.failed => scheme.error,
      PdfSyncState.pending || PdfSyncState.detached => colors.warning,
      PdfSyncState.saving => scheme.primary,
      _ => scheme.onSurfaceVariant,
    };
    final page = controller.pageCount > 0 ? '${controller.currentPage} / ${controller.pageCount}' : '—';
    final description = '$title，第 $page 页，${state.label}';
    final name = title.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
    final style = context.text.titleSmall!.copyWith(fontWeight: FontWeight.w600, height: 1.12);
    final textScale = MediaQuery.textScalerOf(context);
    return Semantics(
      button: true,
      onTap: onTap,
      label: '$description，跳转页码',
      excludeSemantics: true,
      child: Tooltip(
        message: description,
        excludeFromSemantics: true,
        child: ElasticPress(
          onTap: onTap,
          pressedScale: 1.035,
          builder: (context, press) => LiquidGlass(
            borderRadius: height / 2,
            variant: GlassVariant.clear,
            shadow: GlassShadow.button,
            brightness: 1 + .12 * press,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 520, minHeight: height),
              child: LayoutBuilder(
                builder: (context, limits) {
                  final pad = math.min(height * .34, limits.maxWidth * .075);
                  final showPage =
                      textScale.scale(style.fontSize!) * 1.12 + textScale.scale(11) * 1.1 + 5 <= height &&
                      limits.maxWidth > 76;
                  final showDot = state != PdfSyncState.empty && limits.maxWidth > 20;
                  return Padding(
                    padding: EdgeInsets.symmetric(horizontal: pad),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (showDot) ...[
                              DecoratedBox(
                                key: const ValueKey('document sync color'),
                                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                                child: const SizedBox.square(dimension: 6),
                              ),
                              const SizedBox(width: 4),
                            ],
                            Flexible(
                              child: ClipRect(
                                child: ScrollingTitle(text: name, style: style, enabled: scrolling),
                              ),
                            ),
                          ],
                        ),
                        if (showPage)
                          Text(
                            '$page 页',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: context.text.labelSmall?.copyWith(
                              height: 1.1,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ReaderSearchControls extends StatefulWidget {
  const ReaderSearchControls({
    super.key,
    required this.searcher,
    required this.height,
    this.active = true,
    this.focusRequest = 0,
    required this.onClose,
    required this.onShowResults,
  });

  final PdfTextSearcher searcher;
  final double height;
  final bool active;

  /// A changed value puts the keyboard back in the field, its text selected.
  final int focusRequest;
  final VoidCallback onClose;
  final VoidCallback onShowResults;

  @override
  State<ReaderSearchControls> createState() => _ReaderSearchControlsState();
}

class _ReaderSearchControlsState extends State<ReaderSearchControls> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  Timer? _focusDelay;
  bool _caseSensitive = false;

  @override
  void initState() {
    super.initState();
    widget.searcher.addListener(_changed);
    _syncFocus();
  }

  @override
  void didUpdateWidget(covariant ReaderSearchControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        _text.clear();
        _caseSensitive = false;
      }
      _syncFocus();
    } else if (widget.active && oldWidget.focusRequest != widget.focusRequest) {
      _focusDelay?.cancel();
      _focus.requestFocus();
      _text.selection = TextSelection(baseOffset: 0, extentOffset: _text.text.length);
    }
  }

  void _syncFocus() {
    _focusDelay?.cancel();
    // Focus once the field has poured out far enough to type into.
    if (widget.active) _focusDelay = Timer(const Duration(milliseconds: 180), _focus.requestFocus);
  }

  @override
  void dispose() {
    _focusDelay?.cancel();
    widget.searcher.removeListener(_changed);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _search(String v, {bool now = false}) {
    final q = v.trim();
    if (q.isEmpty) {
      widget.searcher.resetTextSearch();
      return;
    }
    widget.searcher.startTextSearch(q, caseInsensitive: !_caseSensitive, goToFirstMatch: true, searchImmediately: now);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.searcher;
    final scheme = context.scheme;
    final has = _text.text.trim().isNotEmpty;
    final status = !has
        ? ''
        : s.isSearching
        ? '${s.matches.length}…'
        : s.matches.isEmpty
        ? '无结果'
        : '${(s.currentIndex ?? 0) + 1}/${s.matches.length}';
    final h = widget.height;
    Widget icon(IconData i, VoidCallback? onTap, String tip) => Tooltip(
      message: tip,
      child: ElasticPress(
        onTap: onTap,
        enabled: onTap != null,
        builder: (context, _) => SizedBox(
          width: h * 0.82,
          height: h,
          child: Icon(i, size: 20, color: onTap == null ? scheme.onSurface.withValues(alpha: 0.3) : scheme.onSurface),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final roomy = constraints.maxWidth > 300;
        return Row(
          children: [
            Expanded(
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
                  const SingleActivator(LogicalKeyboardKey.enter, shift: true): () => s.goToPrevMatch(),
                },
                child: TextField(
                  controller: _text,
                  focusNode: _focus,
                  canRequestFocus: widget.active,
                  style: context.text.bodyMedium,
                  decoration: const InputDecoration(
                    hintText: '搜索全文',
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(vertical: 8),
                  ),
                  onChanged: _search,
                  onSubmitted: (v) {
                    if (s.matches.isNotEmpty) {
                      s.goToNextMatch();
                    } else {
                      _search(v, now: true);
                    }
                    _focus.requestFocus();
                  },
                ),
              ),
            ),
            if (status.isNotEmpty)
              GestureDetector(
                onTap: widget.onShowResults,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: constraints.maxWidth * .28),
                  child: Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.labelMedium?.copyWith(
                      color: s.matches.isEmpty && !s.isSearching ? scheme.error : scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            if (roomy)
              icon(Icons.text_fields_rounded, () {
                setState(() => _caseSensitive = !_caseSensitive);
                _search(_text.text, now: true);
              }, _caseSensitive ? '区分大小写：开' : '区分大小写：关'),
            icon(Icons.keyboard_arrow_up_rounded, s.matches.isEmpty ? null : () => s.goToPrevMatch(), '上一处'),
            icon(Icons.keyboard_arrow_down_rounded, s.matches.isEmpty ? null : () => s.goToNextMatch(), '下一处'),
            icon(Icons.close_rounded, widget.onClose, '关闭 (Esc)'),
            SizedBox(width: h * 0.12),
          ],
        );
      },
    );
  }
}

/// A glass capsule of actions that pops in like a droplet (scale + blur) near
/// a selection.
class FloatingPill extends StatelessWidget {
  const FloatingPill({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SpringBuilder(
      from: 0,
      value: 1,
      spring: Motion.liquid,
      builder: (context, v, child) => Opacity(
        opacity: v.clamp(0.0, 1.0),
        child: Transform.scale(scale: 0.7 + 0.3 * v, child: child),
      ),
      child: LiquidGlass(
        borderRadius: 26,
        variant: GlassVariant.thick,
        shadow: GlassShadow.menu,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }
}

class PillAction extends StatelessWidget {
  const PillAction({super.key, required this.icon, required this.tooltip, required this.onTap, this.color, this.label});

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color? color;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final fg = color ?? context.scheme.onSurface;
    return Tooltip(
      message: tooltip,
      child: ElasticPress(
        onTap: onTap,
        pressedScale: 1.16,
        builder: (context, _) => Container(
          height: 38,
          constraints: const BoxConstraints(minWidth: 38),
          padding: EdgeInsets.symmetric(horizontal: label == null ? 0 : 10),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: fg),
              if (label != null) ...[
                const SizedBox(width: 5),
                Text(label!, style: context.text.labelLarge?.copyWith(color: fg)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class PillDivider extends StatelessWidget {
  const PillDivider({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 1,
    height: 22,
    margin: const EdgeInsets.symmetric(horizontal: 6),
    color: context.colors.divider,
  );
}

/// Vertical page scrubber on the right edge: drag the glass thumb to scroll
/// the PDF synchronously with a live page preview bubble.
class PageScrubber extends StatefulWidget {
  const PageScrubber({
    super.key,
    required this.viewer,
    required this.document,
    required this.pageCount,
    required this.currentPage,
    required this.onGoToPage,
    this.onScrubJump,
  });

  final PdfViewerController viewer;
  final PdfDocument? document;
  final int pageCount;
  final int currentPage;
  final ValueChanged<int> onGoToPage;
  final void Function(int fromPage, int toPage)? onScrubJump;

  @override
  State<PageScrubber> createState() => _PageScrubberState();
}

class _PageScrubberState extends State<PageScrubber> {
  double? _dragFraction;
  int _dragStartPage = 1;
  int _previewPage = 1;
  double _previewTop = 0;

  ({bool horizontal, double minScroll, double range})? _scrollMetrics() {
    final v = widget.viewer;
    if (!v.isReady) return null;
    try {
      final view = v.visibleRect;
      final all = v.documentSize;
      final bm = v.params.boundaryMargin;
      final effH = bm == null || bm.vertical.isInfinite ? all.height : all.height + bm.vertical;
      final rangeY = effH - view.height;
      final effW = bm == null || bm.horizontal.isInfinite ? all.width : all.width + bm.horizontal;
      final rangeX = effW - view.width;
      final layouts = v.layout.pageLayouts;
      final preferHorizontal = layouts.length >= 2 &&
          (layouts.last.center.dx - layouts.first.center.dx).abs() >
              (layouts.last.center.dy - layouts.first.center.dy).abs();
      if (preferHorizontal && rangeX > 1.0) {
        final minX = bm == null || bm.horizontal.isInfinite ? 0.0 : -bm.left;
        return (horizontal: true, minScroll: minX, range: rangeX);
      }
      if (rangeY > 1.0) {
        final minY = bm == null || bm.vertical.isInfinite ? 0.0 : -bm.top;
        return (horizontal: false, minScroll: minY, range: rangeY);
      }
      if (rangeX > 1.0) {
        final minX = bm == null || bm.horizontal.isInfinite ? 0.0 : -bm.left;
        return (horizontal: true, minScroll: minX, range: rangeX);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  double _fraction() {
    final metrics = _scrollMetrics();
    if (metrics == null) {
      if (widget.pageCount <= 1) return 0;
      return ((widget.currentPage - 1) / (widget.pageCount - 1)).clamp(0.0, 1.0);
    }
    try {
      final pos = metrics.horizontal ? -widget.viewer.value.x : -widget.viewer.value.y;
      return ((pos - metrics.minScroll) / metrics.range).clamp(0.0, 1.0);
    } catch (_) {
      return 0;
    }
  }

  int _pageFor(double f) => (1 + (f * (widget.pageCount - 1)).round()).clamp(1, math.max(1, widget.pageCount));

  void _scrollToFraction(double f) {
    final v = widget.viewer;
    if (!v.isReady) return;
    final metrics = _scrollMetrics();
    if (metrics == null) {
      final target = _pageFor(f);
      if (target != (v.pageNumber ?? widget.currentPage)) {
        v.goToPage(pageNumber: target, duration: Duration.zero);
      }
      return;
    }
    try {
      final m = v.value.clone();
      final targetPos = -(f * metrics.range + metrics.minScroll);
      if (metrics.horizontal) {
        m.x = targetPos;
      } else {
        m.y = targetPos;
      }
      v.value = v.makeMatrixInSafeRange(m, forceClamp: true);
    } catch (_) {
      final target = _pageFor(f);
      if (target != (v.pageNumber ?? widget.currentPage)) {
        v.goToPage(pageNumber: target, duration: Duration.zero);
      }
    }
  }

  void _finishDrag(double fallbackFraction) {
    if (_dragFraction == null) return;
    final endFraction = _dragFraction ?? fallbackFraction;
    final v = widget.viewer;
    final endPage = (v.isReady ? v.pageNumber : null) ?? _pageFor(endFraction);
    setState(() => _dragFraction = null);
    if (v.isReady) {
      try {
        v.endUserScroll();
      } catch (_) {}
    }
    if (endPage != _dragStartPage) {
      widget.onScrubJump?.call(_dragStartPage, endPage);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.pageCount <= 1) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        const thumbH = 34.0, thumbW = 46.0;
        final track = math.max(1.0, constraints.maxHeight - thumbH);
        return ListenableBuilder(
          listenable: widget.viewer,
          builder: (context, _) {
            final dragging = _dragFraction != null;
            final f = _dragFraction ?? _fraction();
            final top = track * f;
            final livePage = (widget.viewer.isReady ? widget.viewer.pageNumber : null) ?? widget.currentPage;
            final page = dragging ? livePage : widget.currentPage;
            if (dragging) {
              _previewPage = page;
              _previewTop = (top - 70).clamp(-20.0, math.max(-20.0, track - 120));
            }
            return Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  right: 0,
                  top: top,
                  child: GestureDetector(
                    onVerticalDragStart: (_) {
                      final v = widget.viewer;
                      _dragStartPage = (v.isReady ? v.pageNumber : null) ?? widget.currentPage;
                      _previewPage = _dragStartPage;
                      _previewTop = (top - 70).clamp(-20.0, math.max(-20.0, track - 120));
                      if (v.isReady) {
                        try {
                          v.beginUserScroll();
                        } catch (_) {}
                      }
                      setState(() => _dragFraction = f);
                    },
                    onVerticalDragUpdate: (d) {
                      final next = ((_dragFraction ?? f) + d.delta.dy / track).clamp(0.0, 1.0);
                      _dragFraction = next;
                      _scrollToFraction(next);
                      final updatedPage = (widget.viewer.isReady ? widget.viewer.pageNumber : null) ?? _pageFor(next);
                      _previewPage = updatedPage;
                      _previewTop = (track * next - 70).clamp(-20.0, math.max(-20.0, track - 120));
                      setState(() {});
                    },
                    onVerticalDragEnd: (_) => _finishDrag(f),
                    onVerticalDragCancel: () => _finishDrag(f),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.resizeUpDown,
                      child: SpringBuilder(
                        value: dragging ? 1 : 0,
                        spring: Motion.spatialFast,
                        builder: (context, lift, _) => Transform.scale(
                          scale: 1 + 0.12 * lift,
                          alignment: Alignment.centerRight,
                          child: LiquidGlass(
                            borderRadius: thumbH / 2,
                            variant: GlassVariant.regular,
                            shadow: dragging ? GlassShadow.lens : GlassShadow.button,
                            brightness: 1 + 0.14 * lift.clamp(0.0, 1.2),
                            rimStrength: 1 + 0.65 * lift.clamp(0.0, 1.2),
                            child: SizedBox(
                              width: thumbW,
                              height: thumbH,
                              child: Center(
                                child: Text(
                                  '$page',
                                  style: context.text.labelLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (widget.document != null)
                  SpringBuilder(
                    value: dragging ? 1 : 0,
                    spring: dragging ? Motion.liquid : Motion.fade,
                    builder: (context, t, child) {
                      final o = t.clamp(0.0, 1.0);
                      if (!dragging && o <= 0.01) return const SizedBox.shrink();
                      return Positioned(
                        right: thumbW + 14,
                        top: _previewTop,
                        child: IgnorePointer(
                          child: Opacity(
                            opacity: o,
                            child: Transform.translate(
                              offset: Offset((1 - o) * 10, 0),
                              child: Transform.scale(
                                scale: 0.88 + 0.12 * t,
                                alignment: Alignment.centerRight,
                                child: child,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                    child: FloatingPreview(document: widget.document!, page: _previewPage),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

class FloatingPreview extends StatelessWidget {
  const FloatingPreview({super.key, required this.document, required this.page});

  final PdfDocument document;
  final int page;

  @override
  Widget build(BuildContext context) {
    final p = document.pages[(page - 1).clamp(0, document.pages.length - 1)];
    const w = 132.0;
    final h = w * p.height / p.width;
    return LiquidGlass(
      borderRadius: 18,
      variant: GlassVariant.thick,
      shadow: GlassShadow.menu,
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRSuperellipse(
            borderRadius: Corners.all(10),
            child: SizedBox(
              width: w,
              height: h.clamp(60.0, 220.0),
              child: ColoredBox(color: Colors.white, child: PdfPageView(document: document, pageNumber: page, maximumDpi: 60)),
            ),
          ),
          const SizedBox(height: 6),
          Text('第 $page 页', style: context.text.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}
