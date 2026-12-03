import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/colors.dart';
import '../../models/annotation.dart';
import '../../painting/annotation_painter.dart';
import '../../services/page_text_index.dart';
import '../../state/reader_controller.dart';

/// Per-page annotation overlay mounted through pdfrx's `pageOverlaysBuilder`.
///
/// It paints the page's annotations as crisp vectors, captures drawing input
/// without stealing two-finger zoom from the viewer (a translucent raw
/// listener, not a gesture recogniser), snaps text markup to the page's
/// characters, and hosts interactive note pins, text boxes and the selection
/// chrome used to move or reshape an annotation.
class PageAnnotationLayer extends StatefulWidget {
  const PageAnnotationLayer({
    super.key,
    required this.pageNumber,
    required this.pageSize,
    required this.controller,
    required this.loadText,
    required this.darkPage,
    required this.onCreateNote,
    required this.onCreateTextBox,
    required this.onOpenAnnotation,
  });

  final int pageNumber;
  final Size pageSize;
  final ReaderController controller;
  final Future<PageTextIndex?> Function(int page)? loadText;
  final bool darkPage;
  final void Function(int page, NormPoint at) onCreateNote;
  final void Function(int page, NormPoint at) onCreateTextBox;

  /// Opens the editor / menu for a note or text box.
  final void Function(PdfAnnotation annotation) onOpenAnnotation;

  @override
  State<PageAnnotationLayer> createState() => _PageAnnotationLayerState();
}

class _PageAnnotationLayerState extends State<PageAnnotationLayer> {
  PageTextIndex? _text;
  PdfAnnotation? _preview;
  final List<NormPoint> _ink = [];
  final _inkChanges = ValueNotifier<int>(0);
  NormPoint? _start;
  Offset? _downPos;
  int? _activePointer;
  final Set<int> _pointers = {};
  int? _anchorChar;
  int? _focusChar;
  bool _erasing = false;

  ReaderController get _c => widget.controller;
  Size get _size => widget.pageSize;

  Future<PageTextIndex?>? _loadingText;

  @override
  void initState() {
    super.initState();
    _c.addListener(_warmMarkupText);
    _warmMarkupText();
  }

  @override
  void didUpdateWidget(covariant PageAnnotationLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != _c) {
      oldWidget.controller.removeListener(_warmMarkupText);
      _c.addListener(_warmMarkupText);
    }
    if (oldWidget.pageNumber != widget.pageNumber || oldWidget.loadText != widget.loadText) {
      _loadingText = null;
      _text = null;
    }
    _warmMarkupText();
  }

  void _warmMarkupText() {
    final load = widget.loadText;
    if (!_c.activeTool.isTextMarkup || load == null || _loadingText != null) return;
    final pending = _loadingText = load(widget.pageNumber);
    pending.then(
      (index) {
        if (mounted && identical(_loadingText, pending)) setState(() => _text = index);
      },
      onError: (Object error, StackTrace stack) {
        if (identical(_loadingText, pending)) _loadingText = null;
      },
    );
  }

  @override
  void dispose() {
    _c.removeListener(_warmMarkupText);
    _inkChanges.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _c,
      builder: (context, _) {
        final tool = _c.activeTool;
        final anns = _c.annotationsForPage(widget.pageNumber);
        final selected = _c.selectedAnnotation;
        final selectedHere = selected != null && selected.pageNumber == widget.pageNumber ? selected : null;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            // The page's marks keep their own layer: a pin's bounce or the
            // selection frame never repaints every stroke on the page.
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _StoredAnnotationsPainter(
                      annotations: anns,
                      selectedId: selectedHere?.id,
                      darkPage: widget.darkPage,
                    ),
                  ),
                ),
              ),
            ),
            if (_preview != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _preview is InkAnnotation
                          ? _InkPreviewPainter(_preview! as InkAnnotation, widget.darkPage, _inkChanges)
                          : LiveAnnotationPreviewPainter(preview: _preview, darkPage: widget.darkPage),
                    ),
                  ),
                ),
              ),
            if (!tool.isBrowse) Positioned.fill(child: _inputSurface(tool)),
            for (final box in anns.whereType<TextBoxAnnotation>()) _textBox(box, box.id == selectedHere?.id),
            for (final note in anns.whereType<StickyNoteAnnotation>()) _notePin(note, note.id == selectedHere?.id),
            if (selectedHere != null && selectedHere is! StickyNoteAnnotation && selectedHere is! TextBoxAnnotation)
              ..._selectionChrome(selectedHere),
          ],
        );
      },
    );
  }

  // ------------------------------------------------------------------ input

  Widget _inputSurface(AnnotationTool tool) {
    Widget surface = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onUp,
      onPointerCancel: (e) {
        _pointers.remove(e.pointer);
        _cancel();
      },
    );
    if (_c.stylusOnly) {
      // Claim stylus pointers so the viewer never pans while writing; fingers
      // keep scrolling and zooming.
      surface = RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: {
          EagerGestureRecognizer: GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
            () => EagerGestureRecognizer(supportedDevices: const {PointerDeviceKind.stylus, PointerDeviceKind.invertedStylus}),
            (_) {},
          ),
        },
        child: surface,
      );
    }
    return MouseRegion(
      opaque: false,
      hitTestBehavior: HitTestBehavior.translucent,
      cursor: switch (tool) {
        AnnotationTool.textBox => SystemMouseCursors.text,
        AnnotationTool.stickyNote => SystemMouseCursors.click,
        AnnotationTool.eraser => SystemMouseCursors.cell,
        AnnotationTool.highlight || AnnotationTool.underline || AnnotationTool.strikethrough =>
          (_text?.isEmpty ?? true) ? SystemMouseCursors.precise : SystemMouseCursors.text,
        _ => SystemMouseCursors.precise,
      },
      child: surface,
    );
  }

  NormPoint _norm(Offset p, [double pressure = 1]) => NormPoint.fromOffset(p, _size, pressure: pressure);

  double _pressureOf(PointerEvent e) {
    if (e.kind != PointerDeviceKind.stylus && e.kind != PointerDeviceKind.invertedStylus) return 1;
    final range = e.pressureMax - e.pressureMin;
    final p = range > 0 ? (e.pressure - e.pressureMin) / range : e.pressure;
    return p.clamp(0.05, 1.0);
  }

  bool _accepts(PointerEvent e) {
    if (_c.stylusOnly && e.kind == PointerDeviceKind.touch) return false;
    if (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryMouseButton) return false;
    return true;
  }

  void _onDown(PointerDownEvent e) {
    _pointers.add(e.pointer);
    if (_pointers.length > 1) {
      // A second finger means pinch-zoom: abandon the stroke.
      _cancel();
      return;
    }
    if (!_accepts(e)) return;
    _activePointer = e.pointer;
    _downPos = e.localPosition;
    final tool = e.kind == PointerDeviceKind.invertedStylus ? AnnotationTool.eraser : _c.activeTool;
    final n = _norm(e.localPosition, _pressureOf(e));
    switch (tool) {
      case AnnotationTool.eraser:
        _erasing = true;
        _c.beginTransaction();
        _eraseAt(e.localPosition);
      case AnnotationTool.pen || AnnotationTool.marker:
        _ink
          ..clear()
          ..add(n);
        _updateInkPreview(tool);
      case AnnotationTool.shape:
        _start = n;
        _updateShapePreview(n);
      case AnnotationTool.highlight || AnnotationTool.underline || AnnotationTool.strikethrough:
        _start = n;
        final text = _text;
        _anchorChar = (text == null || text.isEmpty) ? null : text.nearestChar(Offset(n.x, n.y), maxDistance: 0.03);
        _focusChar = _anchorChar;
        _updateMarkupPreview(n);
      default:
        break;
    }
  }

  void _onMove(PointerMoveEvent e) {
    if (e.pointer != _activePointer) return;
    final tool = _erasing ? AnnotationTool.eraser : _c.activeTool;
    switch (tool) {
      case AnnotationTool.eraser:
        _eraseAt(e.localPosition);
      case AnnotationTool.pen || AnnotationTool.marker:
        if (_ink.isEmpty) return;
        if ((_ink.last.toOffset(_size) - e.localPosition).distance < 1.2) return;
        _ink.add(_norm(e.localPosition, _pressureOf(e)));
        _inkChanges.value++;
      case AnnotationTool.shape:
        _updateShapePreview(_norm(e.localPosition));
      case AnnotationTool.highlight || AnnotationTool.underline || AnnotationTool.strikethrough:
        _updateMarkupPreview(_norm(e.localPosition));
      default:
        break;
    }
  }

  void _onUp(PointerUpEvent e) {
    _pointers.remove(e.pointer);
    if (e.pointer != _activePointer) return;
    _activePointer = null;
    final moved = _downPos == null ? 0.0 : (e.localPosition - _downPos!).distance;
    if (_erasing) {
      _erasing = false;
      _c.commitTransaction();
      return;
    }
    final tool = _c.activeTool;
    if (moved < 6 && (tool == AnnotationTool.stickyNote || tool == AnnotationTool.textBox)) {
      final n = _norm(e.localPosition);
      if (tool == AnnotationTool.stickyNote) {
        widget.onCreateNote(widget.pageNumber, n);
      } else {
        widget.onCreateTextBox(widget.pageNumber, n);
      }
      return;
    }
    _commitPreview();
  }

  void _cancel() {
    _activePointer = null;
    if (_erasing) {
      _erasing = false;
      _c.commitTransaction();
    }
    if (_preview != null || _ink.isNotEmpty || _start != null) {
      setState(() {
        _preview = null;
        _ink.clear();
        _start = null;
        _anchorChar = null;
        _focusChar = null;
      });
    }
  }

  void _updateInkPreview(AnnotationTool tool) {
    setState(() {
      _preview = InkAnnotation(
        id: 'preview',
        pageNumber: widget.pageNumber,
        colorValue: _c.activeColor.toARGB32(),
        opacity: _c.opacity,
        createdAt: DateTime.now(),
        points: _ink,
        strokeWidth: _c.strokeWidth,
        isHighlighter: tool == AnnotationTool.marker,
      );
    });
  }

  void _updateShapePreview(NormPoint end) {
    final start = _start;
    if (start == null) return;
    setState(() {
      _preview = ShapeAnnotation(
        id: 'preview',
        pageNumber: widget.pageNumber,
        colorValue: _c.activeColor.toARGB32(),
        opacity: _c.opacity,
        createdAt: DateTime.now(),
        shapeKind: _c.shapeKind,
        start: start,
        end: end,
        strokeWidth: _c.strokeWidth,
        filled: _c.shapeFilled && !_c.shapeKind.isLinear,
      );
    });
  }

  TextMarkupKind get _markupKind => switch (_c.activeTool) {
    AnnotationTool.underline => TextMarkupKind.underline,
    AnnotationTool.strikethrough => TextMarkupKind.strikethrough,
    _ => TextMarkupKind.highlight,
  };

  void _updateMarkupPreview(NormPoint current) {
    final start = _start;
    if (start == null) return;
    List<NormRect> rects;
    final text = _text;
    if (_anchorChar != null && text != null) {
      _focusChar = text.nearestChar(Offset(current.x, current.y), maxDistance: 0.25) ?? _focusChar;
      rects = text.lineRects(_anchorChar!, _focusChar ?? _anchorChar!);
    } else {
      final a = start.toOffset(_size), b = current.toOffset(_size);
      var r = Rect.fromPoints(a, b);
      const minH = 14.0;
      if (r.height < minH) r = Rect.fromLTRB(r.left, r.center.dy - minH / 2, r.right, r.center.dy + minH / 2);
      rects = [NormRect.fromRect(r, _size)];
    }
    setState(() {
      _preview = TextMarkupAnnotation(
        id: 'preview',
        pageNumber: widget.pageNumber,
        colorValue: _c.activeColor.toARGB32(),
        opacity: _c.opacity,
        createdAt: DateTime.now(),
        markupKind: _markupKind,
        rects: rects,
      );
    });
  }

  void _commitPreview() {
    final p = _preview;
    final text = _text;
    final anchor = _anchorChar, focus = _focusChar;
    setState(() {
      _preview = null;
      _start = null;
      _anchorChar = null;
      _focusChar = null;
    });
    if (p == null) {
      _ink.clear();
      return;
    }
    final now = DateTime.now();
    PdfAnnotation? committed;
    switch (p) {
      case InkAnnotation():
        if (_ink.isNotEmpty) {
          committed = InkAnnotation(
            id: _c.nextId(),
            pageNumber: p.pageNumber,
            colorValue: p.colorValue,
            opacity: p.opacity,
            createdAt: now,
            author: _c.author,
            points: List.unmodifiable(_simplify(_ink)),
            strokeWidth: p.strokeWidth,
            isHighlighter: p.isHighlighter,
          );
        }
      case ShapeAnnotation():
        if ((p.end.toOffset(_size) - p.start.toOffset(_size)).distance >= 6) {
          committed = ShapeAnnotation(
            id: _c.nextId(),
            pageNumber: p.pageNumber,
            colorValue: p.colorValue,
            opacity: p.opacity,
            createdAt: now,
            author: _c.author,
            shapeKind: p.shapeKind,
            start: p.start,
            end: p.end,
            strokeWidth: p.strokeWidth,
            filled: p.filled,
          );
        }
      case TextMarkupAnnotation():
        final width = p.rects.fold<double>(0, (w, r) => w + r.width * _size.width);
        if (p.rects.isNotEmpty && width >= 4) {
          final quote = (anchor != null && focus != null && text != null) ? text.textOf(anchor, focus) : (text?.textIn(p.rects.map((r) => r.asRect).toList()) ?? '');
          committed = TextMarkupAnnotation(
            id: _c.nextId(),
            pageNumber: p.pageNumber,
            colorValue: p.colorValue,
            opacity: p.opacity,
            createdAt: now,
            author: _c.author,
            markupKind: p.markupKind,
            rects: p.rects,
            quotedText: quote,
          );
        }
      default:
        break;
    }
    _ink.clear();
    if (committed != null) _c.addAnnotation(committed);
  }

  /// Drops points closer than ~0.6 px apart to keep files small.
  List<NormPoint> _simplify(List<NormPoint> pts) {
    if (pts.length < 3) return pts;
    final out = <NormPoint>[pts.first];
    for (final p in pts.skip(1)) {
      if ((p.toOffset(_size) - out.last.toOffset(_size)).distance >= 0.6) out.add(p);
    }
    if (out.last != pts.last) out.add(pts.last);
    return out;
  }

  void _eraseAt(Offset local) {
    final hit = hitTestPageAnnotation(_c.annotationsForPage(widget.pageNumber), local, _size, tolerancePx: 12);
    if (hit != null) _c.removeAnnotation(hit.id);
  }

  // ------------------------------------------------------ notes & text boxes

  Widget _notePin(StickyNoteAnnotation note, bool selected) {
    final scale = (_size.width / 600).clamp(0.7, 1.8);
    final size = (30.0 * scale).clamp(24.0, 44.0);
    final pos = note.position.toOffset(_size);
    final scheme = context.scheme;
    return Positioned(
      left: (pos.dx - size / 2).clamp(0.0, math.max(0, _size.width - size)),
      top: (pos.dy - size / 2).clamp(0.0, math.max(0, _size.height - size)),
      child: Tooltip(
        message: note.summaryText,
        waitDuration: const Duration(milliseconds: 500),
        child: GestureDetector(
          onTap: () => _tapAnnotation(note),
          onPanStart: (_) => _beginDrag(note),
          onPanUpdate: (d) => _dragBy(note.id, d.delta),
          onPanEnd: (_) => _c.commitTransaction(),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: AnimatedScale(
              scale: selected ? 1.15 : 1,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutBack,
              child: Container(
                width: size,
                height: size,
                decoration: ShapeDecoration(
                  color: note.color,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(size * 0.34),
                    side: BorderSide(color: selected ? scheme.primary : Colors.white.withValues(alpha: 0.95), width: selected ? 2.4 : 1.8),
                  ),
                  shadows: [
                    BoxShadow(color: note.color.withValues(alpha: 0.45), blurRadius: 10, offset: const Offset(0, 3)),
                    BoxShadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 4, offset: const Offset(0, 1.5)),
                  ],
                ),
                child: Icon(
                  Icons.chat_bubble_rounded,
                  size: size * 0.5,
                  color: note.color.computeLuminance() > 0.55 ? const Color(0xFF1C1C1E) : Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _textBox(TextBoxAnnotation box, bool selected) {
    final scale = _size.width / 600;
    final pos = box.position.toOffset(_size);
    final maxW = (box.maxWidth * _size.width).clamp(60.0, _size.width);
    final scheme = context.scheme;
    return Positioned(
      left: pos.dx,
      top: pos.dy,
      child: GestureDetector(
        onTap: () => _tapAnnotation(box),
        onDoubleTap: () => widget.onOpenAnnotation(box),
        onPanStart: (_) => _beginDrag(box),
        onPanUpdate: (d) => _dragBy(box.id, d.delta),
        onPanEnd: (_) => _c.commitTransaction(),
        child: MouseRegion(
          cursor: selected ? SystemMouseCursors.move : SystemMouseCursors.click,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxW),
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: 6 * scale, vertical: 4 * scale),
              decoration: ShapeDecoration(
                color: box.hasBackground ? Colors.white.withValues(alpha: 0.9) : Colors.transparent,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(7 * scale),
                  side: BorderSide(
                    color: selected
                        ? scheme.primary
                        : box.hasBackground
                            ? box.color.withValues(alpha: 0.45)
                            : Colors.transparent,
                    width: selected ? 1.8 : 0.8,
                  ),
                ),
              ),
              child: Text(
                box.text,
                style: TextStyle(
                  color: box.color.withValues(alpha: box.opacity),
                  fontSize: (box.fontSize * scale).clamp(6.0, 80.0),
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _tapAnnotation(PdfAnnotation a) {
    if (_c.activeTool == AnnotationTool.eraser) {
      _c.removeAnnotation(a.id);
      return;
    }
    if (_c.selectedAnnotationId == a.id) {
      widget.onOpenAnnotation(a);
    } else {
      _c.selectAnnotation(a.id);
    }
  }

  void _beginDrag(PdfAnnotation a) {
    if (_c.activeTool == AnnotationTool.eraser) return;
    _c.selectAnnotation(a.id);
    _c.beginTransaction();
  }

  void _dragBy(String id, Offset delta) {
    final current = _c.selectedAnnotation;
    if (current == null || current.id != id) return;
    _c.updateAnnotation(current.translated(delta.dx / _size.width, delta.dy / _size.height), recordUndo: false);
  }

  // -------------------------------------------------------------- selection

  List<Widget> _selectionChrome(PdfAnnotation a) {
    final b = a.bounds;
    final rect = Rect.fromLTRB(b.left * _size.width, b.top * _size.height, b.right * _size.width, b.bottom * _size.height).inflate(8);
    final scheme = context.scheme;
    final widgets = <Widget>[
      Positioned.fromRect(
        rect: rect,
        child: IgnorePointer(child: CustomPaint(painter: _DashedFramePainter(color: scheme.primary))),
      ),
    ];
    if (a.movable && _c.activeTool.isBrowse) {
      widgets.add(
        Positioned.fromRect(
          rect: rect,
          child: MouseRegion(
            cursor: SystemMouseCursors.move,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => _c.beginTransaction(),
              onPanUpdate: (d) => _dragBy(a.id, d.delta),
              onPanEnd: (_) => _c.commitTransaction(),
            ),
          ),
        ),
      );
    }
    if (a is ShapeAnnotation && _c.activeTool.isBrowse) {
      for (final isStart in [true, false]) {
        final pt = (isStart ? a.start : a.end).toOffset(_size);
        widgets.add(
          Positioned(
            left: pt.dx - 11,
            top: pt.dy - 11,
            child: MouseRegion(
              cursor: SystemMouseCursors.precise,
              child: GestureDetector(
                onPanStart: (_) => _c.beginTransaction(),
                onPanUpdate: (d) {
                  final cur = _c.selectedAnnotation;
                  if (cur is! ShapeAnnotation) return;
                  final p = (isStart ? cur.start : cur.end).translate(d.delta.dx / _size.width, d.delta.dy / _size.height);
                  _c.updateAnnotation(isStart ? cur.copyWith(start: p) : cur.copyWith(end: p), recordUndo: false);
                },
                onPanEnd: (_) => _c.commitTransaction(),
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    border: Border.all(color: scheme.primary, width: 2.5),
                    boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 4)],
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }
    return widgets;
  }
}

class _InkPreviewPainter extends CustomPainter {
  _InkPreviewPainter(this.stroke, this.darkPage, Listenable changes) : super(repaint: changes);
  final InkAnnotation stroke;
  final bool darkPage;

  @override
  void paint(Canvas canvas, Size size) =>
      paintPageAnnotations(canvas, Offset.zero & size, [stroke], darkPage: darkPage);

  @override
  bool shouldRepaint(_InkPreviewPainter old) =>
      stroke != old.stroke || darkPage != old.darkPage;
}

class _StoredAnnotationsPainter extends CustomPainter {
  _StoredAnnotationsPainter({required this.annotations, required this.selectedId, required this.darkPage});

  final List<PdfAnnotation> annotations;
  final String? selectedId;
  final bool darkPage;

  @override
  void paint(Canvas canvas, Size size) {
    if (annotations.isEmpty) return;
    paintPageAnnotations(canvas, Offset.zero & size, annotations, selectedId: selectedId, darkPage: darkPage);
  }

  @override
  bool shouldRepaint(_StoredAnnotationsPainter old) =>
      !_sameList(old.annotations, annotations) || old.selectedId != selectedId || old.darkPage != darkPage;

  static bool _sameList(List<PdfAnnotation> a, List<PdfAnnotation> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }
}

class _DashedFramePainter extends CustomPainter {
  _DashedFramePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(10));
    final path = Path()..addRRect(rrect);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    for (final metric in path.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(metric.extractPath(d, math.min(d + 6, metric.length)), paint);
        d += 10;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedFramePainter old) => old.color != color;
}
