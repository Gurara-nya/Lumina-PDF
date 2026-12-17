import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../models/annotation.dart';
import 'ink_geometry.dart';

/// Paints annotations for one page into [pageRect].
///
/// Used by the live page overlay (crisp vector at any zoom), the drawing
/// preview, and the flattened image export.
void paintPageAnnotations(
  ui.Canvas canvas,
  Rect pageRect,
  Iterable<PdfAnnotation> annotations, {
  String? selectedId,
  bool includeWidgets = false,
  bool darkPage = false,
  Set<String> hidden = const {},
}) {
  canvas.save();
  canvas.translate(pageRect.left, pageRect.top);
  canvas.clipRect(Offset.zero & pageRect.size);
  final size = pageRect.size;
  final scale = size.width / 600.0;
  for (final a in annotations) {
    if (hidden.contains(a.id)) continue;
    switch (a) {
      case TextMarkupAnnotation():
        _paintMarkup(canvas, size, scale, a, darkPage);
      case InkAnnotation():
        _paintInk(canvas, size, scale, a, darkPage);
      case ShapeAnnotation():
        _paintShape(canvas, size, scale, a);
      case StickyNoteAnnotation():
        if (includeWidgets) _paintNoteForExport(canvas, size, scale, a);
      case TextBoxAnnotation():
        if (includeWidgets) _paintTextBoxForExport(canvas, size, scale, a);
    }
  }
  canvas.restore();
}

void _paintMarkup(Canvas canvas, Size size, double scale, TextMarkupAnnotation a, bool darkPage) {
  for (final nr in a.rects) {
    final rect = nr.toRect(size);
    if (rect.isEmpty) continue;
    switch (a.markupKind) {
      case TextMarkupKind.highlight:
        final paint = Paint()
          ..color = a.color.withValues(alpha: darkPage ? 0.34 : a.opacity.clamp(0.15, 0.72))
          ..blendMode = darkPage ? BlendMode.srcOver : BlendMode.multiply;
        final inflated = rect.inflate(math.min(rect.height, rect.width) * 0.04);
        canvas.drawRRect(RRect.fromRectAndRadius(inflated, Radius.circular(inflated.height * 0.18)), paint);
      case TextMarkupKind.underline || TextMarkupKind.strikethrough:
        final h = (rect.height * 0.075).clamp(1.0, 4.0 * scale + 1);
        final y = a.markupKind == TextMarkupKind.underline ? rect.bottom - h * 0.6 : rect.center.dy;
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTRB(rect.left, y - h / 2, rect.right, y + h / 2), Radius.circular(h / 2)),
          Paint()..color = a.color.withValues(alpha: a.opacity.clamp(0.45, 1.0)),
        );
    }
  }
}

/// An ink mark's outline, built once in page units (the page 600 wide) and
/// drawn scaled: scrolling and zooming repaint every mark on the page, and
/// smoothing a long stroke on each of those frames adds up.
typedef _InkShape = ({double aspect, double width, Path path, bool filled, Offset? dot});

final _inkShapes = Expando<_InkShape>('ink shapes');

_InkShape _inkShape(InkAnnotation a, double aspect, double width) {
  final pts = [for (final p in a.points) Offset(p.x * 600, p.y * 600 * aspect)];
  if (pts.length == 1) return (aspect: aspect, width: width, path: Path(), filled: false, dot: pts.first);
  if (a.hasPressure && !a.isHighlighter) {
    final smooth = InkGeometry.smooth(pts);
    final radii = [
      for (var i = 0; i < smooth.length; i++) InkGeometry.radiusFor(width, a.points[i.clamp(0, a.points.length - 1)].pressure),
    ];
    return (aspect: aspect, width: width, path: Path()..addPolygon(InkGeometry.outline(smooth, radii), true), filled: true, dot: null);
  }
  final path = Path()..moveTo(pts.first.dx, pts.first.dy);
  if (pts.length == 2) {
    path.lineTo(pts[1].dx, pts[1].dy);
  } else {
    for (var i = 1; i < pts.length - 1; i++) {
      final mid = Offset((pts[i].dx + pts[i + 1].dx) / 2, (pts[i].dy + pts[i + 1].dy) / 2);
      path.quadraticBezierTo(pts[i].dx, pts[i].dy, mid.dx, mid.dy);
    }
    path.lineTo(pts.last.dx, pts.last.dy);
  }
  return (aspect: aspect, width: width, path: path, filled: false, dot: null);
}

void _paintInk(Canvas canvas, Size size, double scale, InkAnnotation a, bool darkPage) {
  if (a.points.isEmpty || size.width <= 0 || scale <= 0) return;
  final w = (a.strokeWidth * scale).clamp(0.6, 80.0);
  final color = a.color.withValues(alpha: a.isHighlighter ? a.opacity.clamp(0.18, 0.55) : a.opacity.clamp(0.15, 1.0));
  final blend = a.isHighlighter && !darkPage ? BlendMode.multiply : BlendMode.srcOver;
  final aspect = size.height / size.width;
  // The width only differs between zooms where it is clamped.
  final width = w / scale;
  var shape = _inkShapes[a];
  if (shape == null || (shape.aspect - aspect).abs() > 1e-4 || (shape.width - width).abs() > 1e-3) {
    shape = _inkShape(a, aspect, width);
    _inkShapes[a] = shape;
  }
  canvas
    ..save()
    ..scale(scale);
  final dot = shape.dot;
  if (dot != null) {
    canvas.drawCircle(dot, width / 2, Paint()..color = color..blendMode = blend);
  } else if (shape.filled) {
    canvas.drawPath(shape.path, Paint()..color = color..blendMode = blend..isAntiAlias = true);
  } else {
    canvas.drawPath(
      shape.path,
      Paint()
        ..color = color
        ..strokeWidth = width
        ..strokeCap = a.isHighlighter ? StrokeCap.square : StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke
        ..blendMode = blend
        ..isAntiAlias = true,
    );
  }
  canvas.restore();
}

void _paintShape(Canvas canvas, Size size, double scale, ShapeAnnotation a) {
  final p1 = a.start.toOffset(size);
  final p2 = a.end.toOffset(size);
  final rect = Rect.fromPoints(p1, p2);
  final w = (a.strokeWidth * scale).clamp(1.0, 40.0);
  final stroke = Paint()
    ..color = a.color.withValues(alpha: a.opacity.clamp(0.15, 1.0))
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..style = PaintingStyle.stroke
    ..isAntiAlias = true;
  final fill = a.filled ? (Paint()..color = a.color.withValues(alpha: (a.opacity * 0.22).clamp(0.05, 0.35))) : null;
  switch (a.shapeKind) {
    case AnnotationShapeKind.rectangle:
      if (fill != null) canvas.drawRect(rect, fill);
      canvas.drawRect(rect, stroke);
    case AnnotationShapeKind.roundedRect:
      final rr = RRect.fromRectAndRadius(rect, Radius.circular(10 * scale));
      if (fill != null) canvas.drawRRect(rr, fill);
      canvas.drawRRect(rr, stroke);
    case AnnotationShapeKind.ellipse:
      if (fill != null) canvas.drawOval(rect, fill);
      canvas.drawOval(rect, stroke);
    case AnnotationShapeKind.line:
      canvas.drawLine(p1, p2, stroke);
    case AnnotationShapeKind.arrow:
      canvas.drawLine(p1, p2, stroke);
      final d = p2 - p1;
      if (d.distance > 4 * scale) {
        final angle = math.atan2(d.dy, d.dx);
        final head = (13.0 * scale + w * 1.4).clamp(8.0, 40.0);
        const spread = 0.46;
        canvas.drawPath(
          Path()
            ..moveTo(p2.dx - head * math.cos(angle - spread), p2.dy - head * math.sin(angle - spread))
            ..lineTo(p2.dx, p2.dy)
            ..lineTo(p2.dx - head * math.cos(angle + spread), p2.dy - head * math.sin(angle + spread)),
          stroke,
        );
      }
  }
}

void _paintNoteForExport(Canvas canvas, Size size, double scale, StickyNoteAnnotation a) {
  final origin = a.position.toOffset(size);
  final r = 12.0 * scale;
  canvas.drawCircle(origin + Offset(0, 2 * scale), r, Paint()..color = Colors.black.withValues(alpha: 0.18)..maskFilter = MaskFilter.blur(BlurStyle.normal, 4 * scale));
  canvas.drawCircle(origin, r, Paint()..color = a.color);
  canvas.drawCircle(origin, r, Paint()..color = Colors.white..strokeWidth = 2 * scale..style = PaintingStyle.stroke);
  final summary = [a.title.trim(), a.content.trim()].where((s) => s.isNotEmpty).join('：');
  if (summary.isEmpty) return;
  final maxW = (size.width * 0.32).clamp(110.0 * scale, 240.0 * scale);
  final tp = TextPainter(
    text: TextSpan(text: summary, style: TextStyle(color: const Color(0xFF1A1D24), fontSize: (10.5 * scale).clamp(8.0, 24.0), height: 1.35)),
    textDirection: TextDirection.ltr,
    maxLines: 6,
    ellipsis: '…',
  )..layout(maxWidth: maxW - 16 * scale);
  final cw = tp.width + 16 * scale, ch = tp.height + 12 * scale;
  var left = origin.dx + r + 6 * scale;
  if (left + cw > size.width - 8 * scale) left = (origin.dx - r - 6 * scale - cw).clamp(8 * scale, size.width - cw);
  final top = (origin.dy - ch / 2).clamp(8 * scale, math.max(8 * scale, size.height - ch - 8 * scale)).toDouble();
  final card = RRect.fromRectAndRadius(Rect.fromLTWH(left, top, cw, ch), Radius.circular(8 * scale));
  canvas.drawRRect(card, Paint()..color = Color.alphaBlend(a.color.withValues(alpha: 0.24), Colors.white.withValues(alpha: 0.95)));
  canvas.drawRRect(card, Paint()..color = a.color..strokeWidth = 1.2 * scale..style = PaintingStyle.stroke);
  tp.paint(canvas, Offset(left + 8 * scale, top + 6 * scale));
}

void _paintTextBoxForExport(Canvas canvas, Size size, double scale, TextBoxAnnotation a) {
  if (a.text.trim().isEmpty) return;
  final origin = a.position.toOffset(size);
  final maxW = (a.maxWidth * size.width).clamp(60 * scale, math.max(60 * scale, size.width - origin.dx - 8 * scale)).toDouble();
  final tp = TextPainter(
    text: TextSpan(text: a.text, style: TextStyle(color: a.color.withValues(alpha: a.opacity), fontSize: (a.fontSize * scale).clamp(8.0, 64.0), height: 1.35, fontWeight: FontWeight.w600)),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxW);
  if (a.hasBackground) {
    final bg = RRect.fromRectAndRadius(Rect.fromLTWH(origin.dx - 6 * scale, origin.dy - 4 * scale, tp.width + 12 * scale, tp.height + 8 * scale), Radius.circular(7 * scale));
    canvas.drawRRect(bg, Paint()..color = Colors.white.withValues(alpha: 0.9));
    canvas.drawRRect(bg, Paint()..color = a.color.withValues(alpha: 0.45)..strokeWidth = 1.0 * scale..style = PaintingStyle.stroke);
  }
  tp.paint(canvas, origin);
}

/// Live preview of the annotation being drawn.
class LiveAnnotationPreviewPainter extends CustomPainter {
  const LiveAnnotationPreviewPainter({required this.preview, this.darkPage = false});

  final PdfAnnotation? preview;
  final bool darkPage;

  @override
  void paint(Canvas canvas, Size size) {
    final p = preview;
    if (p == null) return;
    paintPageAnnotations(canvas, Offset.zero & size, [p], darkPage: darkPage);
  }

  @override
  bool shouldRepaint(covariant LiveAnnotationPreviewPainter old) => old.preview != preview || old.darkPage != darkPage;
}

/// Topmost annotation under [p] (page-local pixels).
PdfAnnotation? hitTestPageAnnotation(
  List<PdfAnnotation> annotations,
  Offset p,
  Size pageSize, {
  double tolerancePx = 14.0,
}) {
  for (var i = annotations.length - 1; i >= 0; i--) {
    final a = annotations[i];
    switch (a) {
      case TextMarkupAnnotation():
        for (final r in a.rects) {
          if (r.toRect(pageSize).inflate(tolerancePx * 0.4).contains(p)) return a;
        }
      case InkAnnotation():
        final pts = [for (final q in a.points) q.toOffset(pageSize)];
        final tol = tolerancePx + a.strokeWidth * pageSize.width / 600 / 2;
        if (pts.length == 1) {
          if ((pts.first - p).distance <= tol) return a;
        } else {
          for (var j = 0; j < pts.length - 1; j++) {
            if (_distToSegment(p, pts[j], pts[j + 1]) <= tol) return a;
          }
        }
      case ShapeAnnotation():
        final p1 = a.start.toOffset(pageSize), p2 = a.end.toOffset(pageSize);
        if (a.shapeKind.isLinear) {
          if (_distToSegment(p, p1, p2) <= tolerancePx) return a;
        } else {
          final rect = Rect.fromPoints(p1, p2);
          final outer = rect.inflate(tolerancePx * 0.6);
          final inner = rect.deflate(tolerancePx * 0.8);
          if (a.filled ? outer.contains(p) : (outer.contains(p) && (inner.isEmpty || !inner.contains(p)))) return a;
        }
      case StickyNoteAnnotation():
        if ((a.position.toOffset(pageSize) - p).distance <= 22) return a;
      case TextBoxAnnotation():
        final pos = a.position.toOffset(pageSize);
        if (Rect.fromLTWH(pos.dx - 8, pos.dy - 8, pageSize.width * a.maxWidth + 16, 60).contains(p)) return a;
    }
  }
  return null;
}

double _distToSegment(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len < 1e-6) return (p - a).distance;
  final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len).clamp(0.0, 1.0);
  return (p - Offset(a.dx + t * ab.dx, a.dy + t * ab.dy)).distance;
}
