import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart' hide PdfAnnotation;

import '../../design/colors.dart';
import '../../design/glass.dart';
import '../../design/motion.dart';

/// One unified multi-line continuous selection contour in viewport coordinates.
class ContinuousSelectionContour {
  const ContinuousSelectionContour({
    required this.path,
    required this.bounds,
    required this.lines,
    required this.cornerRadius,
  });

  /// Smooth closed contour wrapping all consecutive lines in this block,
  /// with both convex outer corners and concave inner step corners filleted.
  final Path path;

  /// Tight bounding box of [path] in viewport coordinates.
  final Rect bounds;

  /// Normalized, margin-snapped line bands that compose this contour.
  final List<Rect> lines;

  /// Effective corner radius used for the contour fillets.
  final double cornerRadius;
}

/// Merges the fragment rects of a selection into one rect per visual line.
/// Word gaps disappear, so a line reads as one continuous band.
List<Rect> mergeSelectionLines(List<Rect> rawRects) {
  final valid = [
    for (final r in rawRects)
      if (!r.isEmpty && r.width > 0.25 && r.height > 0.25 && r.isFinite) r,
  ];
  if (valid.isEmpty) return const [];
  valid.sort((a, b) {
    final dy = a.center.dy - b.center.dy;
    final band = math.min(a.height, b.height) * 0.48;
    if (dy.abs() > band) return dy.compareTo(0);
    return a.left.compareTo(b.left);
  });
  final lines = <Rect>[];
  for (final r in valid) {
    if (lines.isEmpty) {
      lines.add(r);
      continue;
    }
    final prev = lines.last;
    final maxH = math.max(prev.height, r.height);
    final sameLine = (r.center.dy - prev.center.dy).abs() <= maxH * 0.48;
    final hGap = math.max(r.left - prev.right, prev.left - r.right);
    if (sameLine && hGap <= maxH * 1.45) {
      lines[lines.length - 1] = prev.expandToInclude(r);
    } else {
      lines.add(r);
    }
  }
  return lines;
}

/// Groups raw fragment/line rects into contiguous vertical blocks and builds
/// one smooth continuous rounded polygon [Path] per block, so consecutive
/// selected lines read as a single body instead of a stack of boxes.
List<ContinuousSelectionContour> buildContinuousSelectionContours(
  List<Rect> rawRects, {
  double horizontalPadFactor = 0.16,
  double verticalPadFactor = 0.08,
}) {
  final mergedLines = [...mergeSelectionLines(rawRects)];
  if (mergedLines.isEmpty) return const [];

  // Partition merged lines into contiguous vertical blocks.
  mergedLines.sort((a, b) {
    final topCmp = a.top.compareTo(b.top);
    return topCmp != 0 ? topCmp : a.left.compareTo(b.left);
  });

  final blocks = <List<Rect>>[];
  for (final line in mergedLines) {
    List<Rect>? host;
    for (var i = blocks.length - 1; i >= 0; i--) {
      final candidate = blocks[i].last;
      final maxH = math.max(candidate.height, line.height);
      final vGap = line.top - candidate.bottom;
      final hOverlap = math.min(candidate.right, line.right) - math.max(candidate.left, line.left);
      final minOverlap = math.min(6.0, math.min(candidate.width, line.width) * 0.25);
      if (vGap <= maxH * 1.15 && line.bottom > candidate.bottom - 1.0 && hOverlap >= minOverlap) {
        host = blocks[i];
        break;
      }
    }
    if (host != null) {
      host.add(line);
    } else {
      blocks.add([line]);
    }
  }

  // Build a clean, margin-snapped, gap-bridged, filleted contour per block.
  final contours = <ContinuousSelectionContour>[];
  for (final block in blocks) {
    final avgH = block.fold<double>(0, (s, r) => s + r.height) / block.length;
    final padX = (avgH * horizontalPadFactor).clamp(2.0, 6.0);
    final padY = (avgH * verticalPadFactor).clamp(1.0, 3.2);
    final bands = <Rect>[
      for (final r in block) Rect.fromLTRB(r.left - padX, r.top - padY, r.right + padX, r.bottom + padY),
    ];
    // Where the selection opens and closes it stops at the character edge,
    // under the handle's stem (and the loupe's caret); only edges that run on
    // to a margin are padded out.
    final open = math.min(padX, 1.0);
    final last = bands.length - 1;
    bands[0] = Rect.fromLTRB(block.first.left - open, bands[0].top, bands[0].right, bands[0].bottom);
    bands[last] = Rect.fromLTRB(bands[last].left, bands[last].top, block.last.right + open, bands[last].bottom);

    // Bridge vertical gaps/overlaps between consecutive lines seamlessly.
    for (var i = 0; i < bands.length - 1; i++) {
      final a = bands[i];
      final b = bands[i + 1];
      final mid = ((a.bottom + b.top) * 0.5).clamp(a.top + 2.0, math.max(a.top + 2.0, b.bottom - 2.0)).toDouble();
      bands[i] = Rect.fromLTRB(a.left, a.top, a.right, mid);
      bands[i + 1] = Rect.fromLTRB(b.left, mid, b.right, b.bottom);
    }

    // Snap nearly-aligned margins so paragraph edges form crisp straight lines.
    final snapTol = (avgH * 0.20).clamp(2.2, 5.0);
    for (var pass = 0; pass < 2; pass++) {
      for (var i = 0; i < bands.length - 1; i++) {
        var a = bands[i];
        var b = bands[i + 1];
        if ((a.left - b.left).abs() <= snapTol) {
          final left = math.min(a.left, b.left);
          a = Rect.fromLTRB(left, a.top, a.right, a.bottom);
          b = Rect.fromLTRB(left, b.top, b.right, b.bottom);
        }
        if ((a.right - b.right).abs() <= snapTol) {
          final right = math.max(a.right, b.right);
          a = Rect.fromLTRB(a.left, a.top, right, a.bottom);
          b = Rect.fromLTRB(b.left, b.top, right, b.bottom);
        }
        bands[i] = a;
        bands[i + 1] = b;
      }
    }

    // The same proportion as a highlight's corners, so a selection that turns
    // into a highlight keeps its outline.
    final cornerRadius = (avgH * 0.28).clamp(3.5, 9.0);
    final path = _buildFilletedBlockPath(bands, cornerRadius);
    final bounds = bands.reduce((a, b) => a.expandToInclude(b));
    contours.add(ContinuousSelectionContour(path: path, bounds: bounds, lines: bands, cornerRadius: cornerRadius));
  }
  return contours;
}

Path _buildFilletedBlockPath(List<Rect> bands, double maxRadius) {
  if (bands.length == 1) {
    final r = bands.single;
    return glassPath(r, math.min(maxRadius, r.shortestSide / 2));
  }

  // Trace the clockwise orthogonal boundary of the stacked bands.
  final raw = <Offset>[
    Offset(bands.first.left, bands.first.top),
    Offset(bands.first.right, bands.first.top),
  ];
  for (var i = 0; i < bands.length; i++) {
    raw.add(Offset(bands[i].right, bands[i].bottom));
    if (i + 1 < bands.length) {
      raw.add(Offset(bands[i + 1].right, bands[i + 1].top));
    }
  }
  raw.add(Offset(bands.last.left, bands.last.bottom));
  for (var i = bands.length - 1; i >= 0; i--) {
    raw.add(Offset(bands[i].left, bands[i].top));
    if (i > 0) {
      raw.add(Offset(bands[i - 1].left, bands[i - 1].bottom));
    }
  }

  // Deduplicate adjacent identical vertices.
  final dedup = <Offset>[];
  for (final pt in raw) {
    if (dedup.isEmpty || (dedup.last - pt).distance > 0.15) {
      dedup.add(pt);
    }
  }
  while (dedup.length > 1 && (dedup.first - dedup.last).distance <= 0.15) {
    dedup.removeLast();
  }

  // Remove collinear vertices (e.g., flushed left/right margins).
  final pts = <Offset>[];
  final count = dedup.length;
  for (var i = 0; i < count; i++) {
    final prev = dedup[(i - 1 + count) % count];
    final cur = dedup[i];
    final next = dedup[(i + 1) % count];
    final v1 = cur - prev;
    final v2 = next - cur;
    final cross = (v1.dx * v2.dy - v1.dy * v2.dx).abs();
    if (cross > 0.05) pts.add(cur);
  }
  if (pts.length < 3) {
    final bounds = bands.reduce((a, b) => a.expandToInclude(b));
    return glassPath(bounds, math.min(maxRadius, bounds.shortestSide / 2));
  }

  // Fillet every vertex (both convex outer corners and concave inner steps)
  // with continuous-curvature cubic curves.
  const kappa = 0.62;
  final path = Path();
  final n = pts.length;
  for (var i = 0; i < n; i++) {
    final prev = pts[(i - 1 + n) % n];
    final cur = pts[i];
    final next = pts[(i + 1) % n];
    final inVec = prev - cur;
    final outVec = next - cur;
    final dIn = inVec.distance;
    final dOut = outVec.distance;
    final r = math.min(maxRadius, math.min(dIn, dOut) * 0.48);
    final a = dIn > 1e-4 ? cur + inVec * (r / dIn) : cur;
    final b = dOut > 1e-4 ? cur + outVec * (r / dOut) : cur;
    final c1 = Offset.lerp(a, cur, kappa)!;
    final c2 = Offset.lerp(b, cur, kappa)!;
    if (i == 0) {
      path.moveTo(a.dx, a.dy);
    } else {
      path.lineTo(a.dx, a.dy);
    }
    path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, b.dx, b.dy);
  }
  path.close();
  return path;
}

/// The selection the viewer holds right now, or null.
///
/// pdfrx reports a change through `onTextSelectionChange` only once the
/// selection has stood still for 300 ms, far too late to draw from while a
/// mouse or a handle is moving it. It rebuilds its overlays and selection
/// widgets on every change, though, so anything built there reads this.
PdfTextSelectionRange? liveTextSelection(PdfViewerController viewer) {
  if (!viewer.isReady) return null;
  final selection = viewer.textSelectionDelegate;
  return selection.hasSelectedText ? selection.textSelectionPointRange : null;
}

/// Extracts document-space line rects for every page spanned by [range].
///
/// The start and end pages are computed synchronously from the already loaded
/// [PdfPageText] inside [range]; intermediate pages use [cachedPages], or the
/// text the viewer has loaded to paint them. Given [within] (document
/// coordinates), intermediate pages outside it are left out.
Map<int, List<Rect>> extractSelectionDocumentRects({
  required PdfTextSelectionRange range,
  required PdfViewerController viewer,
  Map<int, PdfPageText> cachedPages = const {},
  Rect? within,
}) {
  if (!viewer.isReady || !range.start.isValid || !range.end.isValid) return const {};
  final doc = viewer.document;
  final layouts = viewer.layout.pageLayouts;
  final startPage = range.start.text.pageNumber;
  final endPage = range.end.text.pageNumber;
  final out = <int, List<Rect>>{};

  for (var pageNum = startPage; pageNum <= endPage; pageNum++) {
    if (pageNum < 1 || pageNum > doc.pages.length || pageNum > layouts.length) continue;
    final PdfPageText? pageText;
    final int charStart;
    final int charEnd;
    if (pageNum == startPage && pageNum == endPage) {
      pageText = range.start.text;
      charStart = range.start.index;
      charEnd = range.end.index + 1;
    } else if (pageNum == startPage) {
      pageText = range.start.text;
      charStart = range.start.index;
      charEnd = pageText.charRects.length;
    } else if (pageNum == endPage) {
      pageText = range.end.text;
      charStart = 0;
      charEnd = range.end.index + 1;
    } else {
      if (within != null && !layouts[pageNum - 1].overlaps(within)) continue;
      pageText = cachedPages[pageNum] ?? PdfPageTextCache.forDocument(doc).get(pageNum);
      if (pageText == null) continue;
      charStart = 0;
      charEnd = pageText.charRects.length;
    }
    final clampedStart = charStart.clamp(0, pageText.charRects.length);
    final clampedEnd = charEnd.clamp(clampedStart, pageText.charRects.length);
    if (clampedEnd <= clampedStart) continue;

    final page = doc.pages[pageNum - 1];
    final pageRect = layouts[pageNum - 1];
    final pageRange = PdfPageTextRange(pageText: pageText, start: clampedStart, end: clampedEnd);
    final rects = <Rect>[];
    for (final frag in pageRange.enumerateFragmentBoundingRects()) {
      final r = frag.bounds.toRectInDocument(page: page, pageRect: pageRect);
      if (!r.isEmpty && r.width > 0.2 && r.height > 0.2) rects.add(r);
    }
    if (rects.isNotEmpty) out[pageNum] = rects;
  }
  return out;
}

/// A selection handle held by a finger: the edge it is pulling, where the
/// finger puts that edge (document x), and how far the drawn edge may run
/// ahead of or behind the character it has snapped to (about one character).
@immutable
class SelectionHandleDrag {
  const SelectionHandleDrag({required this.end, required this.x, required this.reach});

  final PdfTextSelectionAnchorType end;
  final double x;
  final double reach;

  /// Where an edge snapped at [edge] is drawn: following the finger, never
  /// more than [reach] from the characters actually selected.
  double follow(double edge) => x.clamp(edge - reach, edge + reach).toDouble();

  @override
  bool operator ==(Object other) => other is SelectionHandleDrag && other.end == end && other.x == x && other.reach == reach;

  @override
  int get hashCode => Object.hash(end, x, reach);
}

/// Paints the active PDF text selection the way the rest of Lumina marks
/// selected text: the accent at [SelectionTint] strength, multiplied into
/// light paper so ink keeps its full contrast (added onto night pages).
///
/// Consecutive lines melt into one continuous body, and the colour pools
/// slightly at the rim like a drop of ink held by surface tension. Nothing
/// refracts or frosts the text.
///
/// While a mouse or a finger moves the selection the outline follows it
/// every frame: a pulled handle's edge tracks the finger between characters
/// (the selection itself still snaps to them), with no easing to fall
/// behind. Changes made without a pointer, and the settle onto a character
/// after release, flow on a short spring.
///
/// It draws the selection the viewer holds at that moment
/// ([liveTextSelection]); built by the viewer's overlay builder, it is
/// rebuilt on every change. The rest comes from listenables, so the
/// selection repaints on its own without rebuilding the reader around it.
class LiquidTextSelectionOverlay extends StatefulWidget {
  const LiquidTextSelectionOverlay({
    super.key,
    required this.viewer,
    required this.viewportSize,
    required this.darkPage,
    this.drag,
    this.tracking,
    this.pages,
    this.cachedPages = const {},
  });

  final PdfViewerController viewer;
  final Size viewportSize;
  final bool darkPage;

  /// The handle a finger is pulling, if any.
  final ValueListenable<SelectionHandleDrag?>? drag;

  /// True while a pointer is down on the page (selecting with a mouse or a
  /// finger): the outline then keeps up with every change.
  final ValueListenable<bool>? tracking;

  /// Fires when [cachedPages] gains a page.
  final Listenable? pages;
  final Map<int, PdfPageText> cachedPages;

  @override
  State<LiquidTextSelectionOverlay> createState() => _LiquidTextSelectionOverlayState();
}

class _LiquidTextSelectionOverlayState extends State<LiquidTextSelectionOverlay>
    with SingleTickerProviderStateMixin {
  static final _flow = SpringSpec.duration(110);

  late final LiquidMotion _motion = LiquidMotion(vsync: this);
  late final SpringValue _presence;

  /// Progress from [_from] to [_to], both in document coordinates so the
  /// flow never lags behind scrolling or zooming.
  late final SpringValue _morph = _motion.spring(1, spec: _flow, epsilon: 0.002);
  Map<int, List<Rect>> _from = const {}, _to = const {};
  PdfTextSelectionRange? _retainedSelection;
  Map<int, PdfPageText> _retainedPages = const {};
  late Listenable _changes;

  @override
  void initState() {
    super.initState();
    final selection = liveTextSelection(widget.viewer);
    _presence = _motion.spring(selection != null ? 1 : 0, spec: LiquidSprings.droplet, epsilon: 0.002);
    if (selection != null) {
      _retainedSelection = selection;
      _retainedPages = widget.cachedPages;
    }
    _changes = _listen();
  }

  Listenable _listen() => Listenable.merge([widget.viewer, _motion, ?widget.drag, ?widget.tracking, ?widget.pages]);

  @override
  void didUpdateWidget(covariant LiquidTextSelectionOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewer != widget.viewer ||
        oldWidget.drag != widget.drag ||
        oldWidget.tracking != widget.tracking ||
        oldWidget.pages != widget.pages) {
      _changes = _listen();
    }
  }

  /// Fades the outline in when a selection appears and out once it is gone.
  /// Runs while building, so it only retargets springs and starts the ticker.
  void _track(PdfTextSelectionRange? selection, BuildContext context) {
    if (selection != null) {
      _retainedSelection = selection;
      _retainedPages = widget.cachedPages;
      if (_presence.target == 1) return;
      // A fresh selection appears in place; only an existing one flows.
      if (_presence.value < 0.05) _to = _from = const {};
      _presence.animateTo(1, LiquidSprings.droplet);
    } else {
      if (_presence.target == 0) return;
      _presence.animateTo(0, SpringSpec.duration(190));
    }
    if (Motion.reduced(context)) {
      _presence.jumpTo(_presence.target);
    } else {
      _motion.kick();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  /// Moves the edge the finger pulls to where the finger is, within reach of
  /// the character it has snapped to.
  static Map<int, List<Rect>> _followFinger(Map<int, List<Rect>> lines, SelectionHandleDrag drag) {
    if (lines.isEmpty) return lines;
    final pages = lines.keys.toList()..sort();
    final first = lines[pages.first]!, last = lines[pages.last]!;
    if (first.isEmpty || last.isEmpty) return lines;
    final start = first.first, end = last.last;
    // The pulled edge: the end it was grabbed by, unless the finger has
    // carried it past the other end (the handles then swap roles).
    var pullsEnd = drag.end == PdfTextSelectionAnchorType.b;
    final nearEnd = (drag.x - end.right).abs() <= drag.reach * 2;
    final nearStart = (drag.x - start.left).abs() <= drag.reach * 2;
    if (pullsEnd && !nearEnd && nearStart) pullsEnd = false;
    if (!pullsEnd && !nearStart && nearEnd) pullsEnd = true;
    if (pullsEnd ? !nearEnd : !nearStart) return lines;
    final page = pullsEnd ? pages.last : pages.first;
    final rows = List.of(lines[page]!);
    if (pullsEnd) {
      rows[rows.length - 1] = Rect.fromLTRB(end.left, end.top, math.max(end.left + 1, drag.follow(end.right)), end.bottom);
    } else {
      rows[0] = Rect.fromLTRB(math.min(start.right - 1, drag.follow(start.left)), start.top, start.right, start.bottom);
    }
    return {...lines, page: rows};
  }

  Map<int, List<Rect>> _shown() {
    final t = _morph.value;
    if (t >= 0.999 || _from.isEmpty) return _to;
    return {
      for (final e in _to.entries)
        e.key: [for (var i = 0; i < e.value.length; i++) Rect.lerp(_from[e.key]![i], e.value[i], t)!],
    };
  }

  static bool _sameLines(Map<int, List<Rect>> a, Map<int, List<Rect>> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      final other = b[e.key];
      if (other == null || other.length != e.value.length) return false;
      for (var i = 0; i < other.length; i++) {
        if (other[i] != e.value[i]) return false;
      }
    }
    return true;
  }

  static bool _sameShape(Map<int, List<Rect>> a, Map<int, List<Rect>> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key]?.length == e.value.length);

  /// Starts flowing towards [next] from wherever the outline is drawn now.
  /// Line count changes (the selection crossed a line) snap, like the text,
  /// and so does everything while a finger is moving the selection.
  void _retarget(Map<int, List<Rect>> next, {required bool live}) {
    if (_sameLines(next, _to)) return;
    final current = _shown();
    final flows = !live && current.isNotEmpty && _sameShape(current, next) && !Motion.reduced(context);
    _from = flows ? current : const {};
    _to = next;
    if (flows) {
      _morph
        ..jumpTo(0)
        ..animateTo(1, _flow);
      _motion.kick();
    } else {
      _morph.jumpTo(1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = context.scheme.primary;
    final viewBounds = (Offset.zero & widget.viewportSize).inflate(48);
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _changes,
        builder: (context, _) {
          final selection = liveTextSelection(widget.viewer);
          _track(selection, context);
          final t = _presence.value.clamp(0.0, 1.0);
          final range = selection ?? _retainedSelection;
          if (range == null || t <= 0.01 || !widget.viewer.isReady) {
            if (selection == null && t <= 0.01) {
              _retainedSelection = null;
              _from = _to = const {};
            }
            return const SizedBox.shrink();
          }

          final docByPage = extractSelectionDocumentRects(
            range: range,
            viewer: widget.viewer,
            cachedPages: selection != null ? widget.cachedPages : _retainedPages,
            // Whole pages selected in between are drawn only where they show.
            within: Rect.fromPoints(
              widget.viewer.localToDocument(viewBounds.topLeft),
              widget.viewer.localToDocument(viewBounds.bottomRight),
            ),
          );
          var lines = {for (final e in docByPage.entries) e.key: mergeSelectionLines(e.value)};
          final drag = selection == null ? null : widget.drag?.value;
          if (drag != null) lines = _followFinger(lines, drag);
          _retarget(lines, live: drag != null || (widget.tracking?.value ?? false));
          final shown = _shown();
          if (shown.isEmpty) return const SizedBox.shrink();

          final contours = <ContinuousSelectionContour>[];
          for (final lines in shown.values) {
            final local = <Rect>[];
            for (final docRect in lines) {
              final r = Rect.fromPoints(
                widget.viewer.documentToLocal(docRect.topLeft),
                widget.viewer.documentToLocal(docRect.bottomRight),
              );
              if (r.overlaps(viewBounds)) local.add(r);
            }
            if (local.isNotEmpty) contours.addAll(buildContinuousSelectionContours(local));
          }
          if (contours.isEmpty) return const SizedBox.shrink();
          // Painted straight onto the page layer (no opacity group), so the
          // tint modulates the paper itself rather than an empty layer.
          return CustomPaint(
            size: widget.viewportSize,
            painter: _SelectionPainter(
              contours: contours,
              accent: accent,
              darkPage: widget.darkPage,
              opacity: t,
            ),
          );
        },
      ),
    );
  }
}

class _SelectionPainter extends CustomPainter {
  const _SelectionPainter({
    required this.contours,
    required this.accent,
    required this.darkPage,
    required this.opacity,
  });

  final List<ContinuousSelectionContour> contours;
  final Color accent;
  final bool darkPage;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    // Only blends the GPU does in fixed function. Multiply and screen are
    // "advanced" blends in Impeller: each draw copies the backdrop, and under
    // a clip (the loupe) the result can land outside the clip. Over opaque
    // paper, modulating by white→accent is exactly a multiply at that
    // strength, so ink stays black; on night pages the tint is added, so
    // light text stays light.
    final a = SelectionTint.alpha(darkSurface: darkPage) * opacity;
    final solid = accent.withValues(alpha: 1);
    final body = darkPage
        ? (Paint()
            ..color = solid.withValues(alpha: a * 0.75)
            ..blendMode = BlendMode.plus)
        : (Paint()
            ..color = Color.lerp(Colors.white, solid, a)!
            ..blendMode = BlendMode.modulate);
    for (final c in contours) {
      canvas.drawPath(c.path, body);
      // A soft, slightly deeper rim inside the outline: the meniscus. Its
      // blurred edge fades through transparent, which modulate would turn
      // black, so it is laid on normally (added on night pages).
      final rim = (c.cornerRadius * 0.55).clamp(2.0, 4.0);
      canvas
        ..save()
        ..clipPath(c.path);
      canvas.drawPath(
        c.path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = rim * 2
          ..color = solid.withValues(alpha: (darkPage ? 0.18 : 0.13) * opacity)
          ..blendMode = darkPage ? BlendMode.plus : BlendMode.srcOver
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, rim * 0.6),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_SelectionPainter old) =>
      old.contours != contours || old.accent != accent || old.darkPage != darkPage || old.opacity != opacity;
}

// ---------------------------------------------------------------------------
// Selection handles and loupe
// ---------------------------------------------------------------------------

const double _kHandleWidth = 32.0;
const double _kHandleOrbMargin = 16.0;

double _screenLineHeight(PdfTextSelectionAnchor anchor, PdfViewerController viewer) {
  final zoom = viewer.isReady ? viewer.currentZoom : 1.0;
  final raw = anchor.rect.height * zoom;
  return raw.clamp(12.0, 120.0);
}

/// Positions the handles so their caret stems sit flush on the exact
/// start/end edges of the selected text.
Offset calcLiquidSelectionHandleOffset(
  BuildContext context,
  PdfTextSelectionAnchor anchor,
  PdfViewerTextSelectionAnchorHandleState state,
  PdfViewerController viewer,
) {
  final lineH = _screenLineHeight(anchor, viewer);
  final isStart = anchor.type == PdfTextSelectionAnchorType.a;
  final rtl = anchor.direction == PdfTextDirection.rtl || anchor.direction == PdfTextDirection.vrtl;
  if (isStart) {
    return Offset(rtl ? -_kHandleWidth / 2 : _kHandleWidth / 2, lineH);
  }
  return Offset(rtl ? _kHandleWidth / 2 : -_kHandleWidth / 2, -lineH);
}

/// A selection handle in the accent: a caret stem capped with a knob. Grabbed,
/// the knob swells into a drop with a soft halo, the same response a pressed
/// switch or slider thumb gives.
///
/// A held handle follows [drag] along the line every frame, as the outline
/// does, and glides back onto its character when released.
Widget buildLiquidSelectionHandle(
  BuildContext context,
  PdfTextSelectionAnchor anchor,
  PdfViewerTextSelectionAnchorHandleState state,
  PdfViewerController viewer, {
  ValueListenable<SelectionHandleDrag?>? drag,
}) {
  final handle = _selectionHandle(context, anchor, state, viewer);
  final horizontal = anchor.direction == PdfTextDirection.ltr;
  if (drag == null || !horizontal) return handle;
  final isStart = anchor.type == PdfTextSelectionAnchorType.a;
  final edge = isStart ? anchor.rect.left : anchor.rect.right;
  return ValueListenableBuilder<SelectionHandleDrag?>(
    valueListenable: drag,
    child: handle,
    builder: (context, d, child) {
      final held = d != null && d.end == anchor.type && state == PdfViewerTextSelectionAnchorHandleState.dragging;
      final zoom = viewer.isReady ? viewer.currentZoom : 1.0;
      final dx = held ? (d.follow(edge) - edge) * zoom : 0.0;
      return TweenAnimationBuilder<double>(
        tween: Tween(end: dx),
        duration: held || Motion.reduced(context) ? Duration.zero : const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
        child: child,
        builder: (context, x, child) => Transform.translate(offset: Offset(x, 0), child: child),
      );
    },
  );
}

Widget _selectionHandle(
  BuildContext context,
  PdfTextSelectionAnchor anchor,
  PdfViewerTextSelectionAnchorHandleState state,
  PdfViewerController viewer,
) {
  final lineH = _screenLineHeight(anchor, viewer);
  final isStart = anchor.type == PdfTextSelectionAnchorType.a;
  final accent = context.scheme.primary;
  final dark = context.colors.isDark;
  final target = switch (state) {
    PdfViewerTextSelectionAnchorHandleState.dragging => 1.0,
    PdfViewerTextSelectionAnchorHandleState.hover => 0.4,
    PdfViewerTextSelectionAnchorHandleState.normal => 0.0,
  };
  return SizedBox(
    width: _kHandleWidth,
    height: lineH + _kHandleOrbMargin,
    child: TweenAnimationBuilder<double>(
      tween: Tween(end: target),
      duration: Motion.reduced(context) ? Duration.zero : const Duration(milliseconds: 260),
      curve: Motion.liquidCurve,
      builder: (context, grab, _) => CustomPaint(
        painter: _SelectionHandlePainter(
          isStart: isStart,
          lineHeight: lineH,
          accent: accent,
          dark: dark,
          grab: grab,
        ),
      ),
    ),
  );
}

class _SelectionHandlePainter extends CustomPainter {
  const _SelectionHandlePainter({
    required this.isStart,
    required this.lineHeight,
    required this.accent,
    required this.dark,
    required this.grab,
  });

  final bool isStart;
  final double lineHeight;
  final Color accent;
  final bool dark;

  /// 0 at rest, 0.4 under a hovering pointer, 1 while dragged (may overshoot).
  final double grab;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final g = grab.clamp(0.0, 1.2);
    final knob = 5.5 + 2.6 * g;
    final stemTop = isStart ? _kHandleOrbMargin - 2 : 0.0;
    final stemBottom = isStart ? size.height : lineHeight + 2;
    final center = Offset(cx, isStart ? _kHandleOrbMargin - knob * 0.55 : lineHeight + knob * 0.55);

    // Caret stem, with the knob's shadow tone behind it for contrast on ink.
    canvas.drawLine(
      Offset(cx, stemTop),
      Offset(cx, stemBottom),
      Paint()
        ..color = accent
        ..strokeWidth = 2 + 0.4 * g
        ..strokeCap = StrokeCap.round,
    );

    // Halo while held: the drop presses into the page.
    if (g > 0.01) {
      canvas.drawCircle(
        center,
        knob + 6 * g,
        Paint()..color = accent.withValues(alpha: (dark ? 0.26 : 0.18) * g.clamp(0.0, 1.0)),
      );
    }
    canvas.drawCircle(
      center + const Offset(0, 1.2),
      knob + 0.5,
      Paint()
        ..color = Colors.black.withValues(alpha: dark ? 0.42 : 0.22)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.2),
    );
    canvas.drawCircle(center, knob, Paint()..color = accent);
    canvas.drawCircle(
      center,
      knob - 0.75,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.white.withValues(alpha: 0.92),
    );
  }

  @override
  bool shouldRepaint(_SelectionHandlePainter old) =>
      old.isStart != isStart ||
      old.lineHeight != lineHeight ||
      old.accent != accent ||
      old.dark != dark ||
      old.grab != grab;
}

/// The part of the page the loupe magnifies: the anchored character with two
/// line heights of context on either side (document coordinates).
Rect liquidMagnifierRect(
  PdfTextSelectionAnchor textAnchor,
  PdfViewerSelectionMagnifierParams params,
  Offset clampedPointerPosition,
) {
  final rect = textAnchor.rect;
  final vertical = textAnchor.direction == PdfTextDirection.vrtl;
  final unit = vertical ? rect.width : rect.height;
  final (v, h) = vertical ? (0.2, 2.0) : (2.0, 0.2);
  return Rect.fromLTRB(rect.left - unit * v, rect.top - unit * h, rect.right + unit * v, rect.bottom + unit * h);
}

/// The loupe shown while a handle is dragged with a finger: a glass capsule
/// with the same rim and lens shadow as every other glass surface around the
/// magnified page, which shows the selection and the caret exactly where the
/// handle will drop them. [selection] returns the selected lines in document
/// coordinates.
Widget buildLiquidSelectionMagnifier(
  BuildContext context,
  PdfTextSelectionAnchor textAnchor,
  PdfViewerSelectionMagnifierParams params,
  Widget magnifierContent,
  Size magnifierContentSize,
  Offset pointerPosition,
  Offset magnifierPosition, {
  List<Rect> Function()? selection,
  bool darkPage = false,
}) {
  final scheme = context.scheme;
  final dark = context.colors.isDark;
  final ratio = (magnifierContentSize.width / math.max(1.0, magnifierContentSize.height)).clamp(1.7, 3.0);
  const h = 56.0;
  final w = (h * ratio).clamp(112.0, 172.0);
  const r = h / 2;
  final source = liquidMagnifierRect(textAnchor, params, pointerPosition);
  // The viewer scales the page to cover the loupe from its top-left corner.
  final scale = math.max(w / math.max(source.width, 0.001), h / math.max(source.height, 0.001));
  Rect toLoupe(Rect doc) => Rect.fromLTRB(
    (doc.left - source.left) * scale,
    (doc.top - source.top) * scale,
    (doc.right - source.left) * scale,
    (doc.bottom - source.top) * scale,
  );
  final lines = [
    for (final doc in selection?.call() ?? const <Rect>[])
      if (doc.overlaps(source.inflate(source.height))) toLoupe(doc),
  ];
  final anchor = toLoupe(textAnchor.rect);
  final caretX = textAnchor.type == PdfTextSelectionAnchorType.a ? anchor.left : anchor.right;
  return SpringBuilder(
    from: 0,
    value: 1,
    spring: Motion.liquid,
    builder: (context, v, child) => Opacity(
      opacity: v.clamp(0.0, 1.0),
      child: Transform.scale(scale: 0.78 + 0.22 * v, alignment: Alignment.bottomCenter, child: child),
    ),
    child: Container(
      width: w,
      height: h,
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(r)),
        shadows: glassLensShadows(dark: dark),
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(r),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: darkPage ? const Color(0xFF1C1F24) : Colors.white),
            magnifierContent,
            IgnorePointer(
              child: CustomPaint(
                painter: _LoupePainter(
                  radius: r,
                  accent: scheme.primary,
                  dark: dark,
                  darkPage: darkPage,
                  contours: buildContinuousSelectionContours(lines),
                  caret: Rect.fromLTRB(caretX - 1, anchor.top, caretX + 1, anchor.bottom),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _LoupePainter extends CustomPainter {
  const _LoupePainter({
    required this.radius,
    required this.accent,
    required this.dark,
    required this.darkPage,
    required this.contours,
    required this.caret,
  });

  final double radius;
  final Color accent;
  final bool dark, darkPage;
  final List<ContinuousSelectionContour> contours;
  final Rect caret;

  @override
  void paint(Canvas canvas, Size size) {
    if (contours.isNotEmpty) {
      _SelectionPainter(contours: contours, accent: accent, darkPage: darkPage, opacity: 1).paint(canvas, size);
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(caret, const Radius.circular(1)),
      Paint()..color = accent,
    );
    paintGlassRim(canvas, glassShape(Offset.zero & size, radius), dark: dark, strength: 1.6);
  }

  @override
  bool shouldRepaint(_LoupePainter old) =>
      old.radius != radius ||
      old.accent != accent ||
      old.dark != dark ||
      old.darkPage != darkPage ||
      old.contours != contours ||
      old.caret != caret;
}
