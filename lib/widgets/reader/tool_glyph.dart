import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../models/annotation.dart';

/// Three line drawings on the same 24-unit grid. The slider moves ink into
/// each tool using its existing emphasis, including while a drag is paused.
class ToolGlyph extends StatelessWidget {
  const ToolGlyph({super.key, required this.group, required this.emphasis, required this.color});
  final ToolGroup group;
  final double emphasis;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (group != ToolGroup.ink && group != ToolGroup.markup && group != ToolGroup.eraser) {
      return EmphasisIcon(group.icon, activeIcon: group.activeIcon, emphasis: emphasis, size: 22, color: color);
    }
    return CustomPaint(size: const Size.square(22), painter: _ToolDrawing(group, emphasis, color));
  }
}

class _ToolDrawing extends CustomPainter {
  const _ToolDrawing(this.group, this.emphasis, this.color);
  final ToolGroup group;
  final double emphasis;
  final Color color;

  // Author all three upright, with the working end down. Rotate as a unit so
  // nib, chisel and eraser keep a common angle and optical centre.
  static final _nib = Path()
    ..moveTo(8, 3)
    ..quadraticBezierTo(12, 1.5, 16, 3)
    ..lineTo(16, 12.5)
    ..lineTo(12, 21.5)
    ..lineTo(8, 12.5)
    ..close();
  static final _marker = Path()
    ..moveTo(7.5, 3)
    ..lineTo(16.5, 3)
    ..lineTo(16.5, 12.5)
    ..lineTo(14.5, 15.5)
    ..lineTo(14.5, 19)
    ..lineTo(9.5, 21)
    ..lineTo(9.5, 15.5)
    ..lineTo(7.5, 12.5)
    ..close();
  static final _eraser = Path()..addRRect(RRect.fromRectAndRadius(const Rect.fromLTRB(7.4, 3, 16.6, 20.5), const Radius.circular(2)));
  static final _nibLines = Path()
    ..moveTo(8.5, 11.7)
    ..lineTo(15.5, 11.7)
    ..moveTo(12, 16.8)
    ..lineTo(12, 21);
  static final _markerLines = Path()
    ..moveTo(8, 12.1)
    ..lineTo(16, 12.1)
    ..moveTo(9.5, 15.8)
    ..lineTo(14.5, 15.8);
  static final _eraserLines = Path()
    ..moveTo(7.7, 12.6)
    ..lineTo(16.3, 12.6);

  @override
  void paint(Canvas canvas, Size size) {
    final (outline, detail) = switch (group) {
      ToolGroup.ink => (_nib, _nibLines),
      ToolGroup.markup => (_marker, _markerLines),
      _ => (_eraser, _eraserLines),
    };
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    canvas.translate(12, 12);
    canvas.rotate(0.60);
    canvas.translate(-12, -12);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 1.55 + 0.45 * emphasis;
    if (emphasis > 0) {
      canvas.save();
      canvas.clipPath(outline);
      canvas.drawRect(Rect.fromLTRB(6, 22 - emphasis * 19.5, 18, 22), Paint()..color = color.withValues(alpha: 0.48 * emphasis));
      canvas.restore();
    }
    canvas.drawPath(outline, line);
    canvas.drawPath(detail, line..strokeWidth = 1.35);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ToolDrawing old) => group != old.group || emphasis != old.emphasis || color != old.color;
}
