import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Tools available in the reader. Several tools are grouped in the dock
/// (text markup variants, pen/marker) and switched in the style tray.
enum AnnotationTool {
  browse('浏览', Icons.near_me_outlined, Icons.near_me_rounded),
  highlight('高亮', Icons.border_color_outlined, Icons.border_color_rounded),
  underline('下划线', Icons.format_underlined_rounded, Icons.format_underlined_rounded),
  strikethrough('删除线', Icons.strikethrough_s_rounded, Icons.strikethrough_s_rounded),
  pen('钢笔', Icons.draw_outlined, Icons.draw_rounded),
  marker('荧光笔', Icons.brush_outlined, Icons.brush_rounded),
  shape('图形', Icons.category_outlined, Icons.category_rounded),
  stickyNote('便签', Icons.sticky_note_2_outlined, Icons.sticky_note_2_rounded),
  textBox('文字', Icons.text_fields_rounded, Icons.text_fields_rounded),
  eraser('橡皮', Icons.auto_fix_off_outlined, Icons.auto_fix_normal_rounded);

  const AnnotationTool(this.label, this.icon, this.activeIcon);

  final String label;
  final IconData icon;
  final IconData activeIcon;

  bool get isBrowse => this == AnnotationTool.browse;
  bool get isTextMarkup =>
      this == AnnotationTool.highlight || this == AnnotationTool.underline || this == AnnotationTool.strikethrough;
  bool get isInk => this == AnnotationTool.pen || this == AnnotationTool.marker;
  bool get supportsStyleTray => !isBrowse && this != AnnotationTool.eraser;

  /// The dock slot this tool lives in.
  ToolGroup get group => switch (this) {
    AnnotationTool.browse => ToolGroup.browse,
    AnnotationTool.highlight || AnnotationTool.underline || AnnotationTool.strikethrough => ToolGroup.markup,
    AnnotationTool.pen || AnnotationTool.marker => ToolGroup.ink,
    AnnotationTool.shape => ToolGroup.shape,
    AnnotationTool.stickyNote => ToolGroup.note,
    AnnotationTool.textBox => ToolGroup.text,
    AnnotationTool.eraser => ToolGroup.eraser,
  };
}

/// Dock slots — what the user sees as one button.
enum ToolGroup {
  browse('浏览', Icons.near_me_outlined, Icons.near_me_rounded, AnnotationTool.browse),
  markup('标记', Icons.border_color_outlined, Icons.border_color_rounded, AnnotationTool.highlight),
  ink('画笔', Icons.draw_outlined, Icons.draw_rounded, AnnotationTool.pen),
  shape('图形', Icons.category_outlined, Icons.category_rounded, AnnotationTool.shape),
  note('便签', Icons.sticky_note_2_outlined, Icons.sticky_note_2_rounded, AnnotationTool.stickyNote),
  text('文字', Icons.text_fields_rounded, Icons.text_fields_rounded, AnnotationTool.textBox),
  eraser('橡皮', Icons.auto_fix_off_outlined, Icons.auto_fix_normal_rounded, AnnotationTool.eraser);

  const ToolGroup(this.label, this.icon, this.activeIcon, this.defaultTool);

  final String label;
  final IconData icon;
  final IconData activeIcon;
  final AnnotationTool defaultTool;
}

enum AnnotationShapeKind {
  rectangle('矩形', Icons.crop_square_rounded),
  roundedRect('圆角框', Icons.rounded_corner_rounded),
  ellipse('椭圆', Icons.circle_outlined),
  line('直线', Icons.horizontal_rule_rounded),
  arrow('箭头', Icons.north_east_rounded);

  const AnnotationShapeKind(this.label, this.icon);

  final String label;
  final IconData icon;

  bool get isLinear => this == AnnotationShapeKind.line || this == AnnotationShapeKind.arrow;

  static AnnotationShapeKind fromName(String? name) =>
      AnnotationShapeKind.values.firstWhere((e) => e.name == name, orElse: () => AnnotationShapeKind.rectangle);
}

enum TextMarkupKind {
  highlight('高亮'),
  underline('下划线'),
  strikethrough('删除线');

  const TextMarkupKind(this.label);

  final String label;

  static TextMarkupKind fromName(String? name) =>
      TextMarkupKind.values.firstWhere((e) => e.name == name, orElse: () => TextMarkupKind.highlight);
}

/// Curated annotation palette, legible on light and dark pages.
abstract final class AnnotationColors {
  static const List<Color> swatches = [
    Color(0xFFFFD43B), // yellow
    Color(0xFF4ADE80), // green
    Color(0xFF38BDF8), // blue
    Color(0xFFFB7185), // pink
    Color(0xFFA78BFA), // purple
    Color(0xFFFB923C), // orange
    Color(0xFFEF4444), // red
    Color(0xFF2563EB), // ink blue
    Color(0xFF1E293B), // ink black
  ];

  static const List<String> names = ['黄色', '绿色', '蓝色', '粉色', '紫色', '橙色', '红色', '墨蓝', '墨黑'];
  static const List<String> emoji = ['🟨', '🟩', '🟦', '🩷', '🟪', '🟧', '🟥', '🔵', '⬛'];

  static int nearestIndex(Color c) {
    var best = 0;
    var bestD = double.infinity;
    for (var i = 0; i < swatches.length; i++) {
      final s = swatches[i];
      final d = math.pow(s.r - c.r, 2) + math.pow(s.g - c.g, 2) + math.pow(s.b - c.b, 2);
      if (d < bestD) {
        bestD = d.toDouble();
        best = i;
      }
    }
    return best;
  }

  static String nameOf(Color c) => names[nearestIndex(c)];
  static String emojiOf(Color c) => emoji[nearestIndex(c)];
}

/// Page-normalised point, x/y in [0, 1] from the top-left of the displayed page.
@immutable
class NormPoint {
  const NormPoint(this.x, this.y, {this.pressure = 1.0});

  final double x;
  final double y;

  /// Pen pressure in [0, 1]; 1.0 for devices without pressure.
  final double pressure;

  Offset toOffset(Size pageSize) => Offset(x * pageSize.width, y * pageSize.height);

  factory NormPoint.fromOffset(Offset offset, Size pageSize, {double pressure = 1.0}) {
    final nx = pageSize.width > 0 ? (offset.dx / pageSize.width).clamp(0.0, 1.0) : 0.0;
    final ny = pageSize.height > 0 ? (offset.dy / pageSize.height).clamp(0.0, 1.0) : 0.0;
    return NormPoint(nx, ny, pressure: pressure);
  }

  NormPoint translate(double dx, double dy) =>
      NormPoint((x + dx).clamp(0.0, 1.0), (y + dy).clamp(0.0, 1.0), pressure: pressure);

  Map<String, dynamic> toJson() => {
    'x': double.parse(x.toStringAsFixed(5)),
    'y': double.parse(y.toStringAsFixed(5)),
    if ((pressure - 1.0).abs() > 0.01) 'p': double.parse(pressure.toStringAsFixed(3)),
  };

  factory NormPoint.fromJson(Map<String, dynamic> json) => NormPoint(
    (json['x'] as num).toDouble(),
    (json['y'] as num).toDouble(),
    pressure: (json['p'] as num?)?.toDouble() ?? 1.0,
  );
}

/// Page-normalised rectangle.
@immutable
class NormRect {
  const NormRect(this.left, this.top, this.right, this.bottom);

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;

  Rect toRect(Size pageSize) =>
      Rect.fromLTRB(left * pageSize.width, top * pageSize.height, right * pageSize.width, bottom * pageSize.height);

  Rect get asRect => Rect.fromLTRB(left, top, right, bottom);

  factory NormRect.fromRect(Rect rect, Size pageSize) {
    final l = (rect.left / pageSize.width).clamp(0.0, 1.0);
    final t = (rect.top / pageSize.height).clamp(0.0, 1.0);
    final r = (rect.right / pageSize.width).clamp(0.0, 1.0);
    final b = (rect.bottom / pageSize.height).clamp(0.0, 1.0);
    return NormRect(math.min(l, r), math.min(t, b), math.max(l, r), math.max(t, b));
  }

  factory NormRect.fromNormRect(Rect r) => NormRect(
    r.left.clamp(0.0, 1.0),
    r.top.clamp(0.0, 1.0),
    r.right.clamp(0.0, 1.0),
    r.bottom.clamp(0.0, 1.0),
  );

  NormRect translate(double dx, double dy) => NormRect(left + dx, top + dy, right + dx, bottom + dy);

  Map<String, dynamic> toJson() => {
    'l': double.parse(left.toStringAsFixed(5)),
    't': double.parse(top.toStringAsFixed(5)),
    'r': double.parse(right.toStringAsFixed(5)),
    'b': double.parse(bottom.toStringAsFixed(5)),
  };

  factory NormRect.fromJson(Map<String, dynamic> json) => NormRect(
    (json['l'] as num).toDouble(),
    (json['t'] as num).toDouble(),
    (json['r'] as num).toDouble(),
    (json['b'] as num).toDouble(),
  );
}

DateTime _date(Object? v) => DateTime.tryParse(v as String? ?? '') ?? DateTime.now();

/// Base class of every annotation Lumina can draw, edit and write into a PDF.
@immutable
sealed class PdfAnnotation {
  const PdfAnnotation({
    required this.id,
    required this.pageNumber,
    required this.colorValue,
    required this.opacity,
    required this.createdAt,
    this.modifiedAt,
    this.author = '',
    this.comment = '',
  });

  final String id;
  final int pageNumber;
  final int colorValue;
  final double opacity;
  final DateTime createdAt;
  final DateTime? modifiedAt;
  final String author;

  /// Free-form comment attached to the annotation.
  final String comment;

  Color get color => Color(colorValue);
  DateTime get updatedAt => modifiedAt ?? createdAt;
  String get typeLabel;
  IconData get icon;

  /// The most meaningful one-line text for lists.
  String get summaryText;

  /// Normalised bounds on the page (used for hit testing, selection, export).
  Rect get bounds;

  /// Whether the annotation can be dragged to a new position.
  bool get movable => true;

  Map<String, dynamic> toJson();

  PdfAnnotation copyWithCommon({
    int? colorValue,
    double? opacity,
    String? comment,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
  });

  PdfAnnotation translated(double dx, double dy);

  Map<String, dynamic> _baseJson(String kind) => {
    'kind': kind,
    'id': id,
    'pageNumber': pageNumber,
    'colorValue': colorValue,
    'opacity': opacity,
    'createdAt': createdAt.toIso8601String(),
    if (modifiedAt != null) 'modifiedAt': modifiedAt!.toIso8601String(),
    if (author.isNotEmpty) 'author': author,
    if (comment.isNotEmpty) 'comment': comment,
  };

  static PdfAnnotation fromJson(Map<String, dynamic> json) {
    final kind = json['kind'] as String? ?? '';
    return switch (kind) {
      'textMarkup' => TextMarkupAnnotation.fromJson(json),
      'ink' => InkAnnotation.fromJson(json),
      'shape' => ShapeAnnotation.fromJson(json),
      'stickyNote' => StickyNoteAnnotation.fromJson(json),
      'textBox' => TextBoxAnnotation.fromJson(json),
      _ => throw FormatException('Unknown annotation kind: $kind'),
    };
  }
}

Rect _union(Iterable<Rect> rects) {
  Rect? out;
  for (final r in rects) {
    out = out == null ? r : out.expandToInclude(r);
  }
  return out ?? Rect.zero;
}

/// Highlight / underline / strikethrough over one or more line rectangles.
@immutable
class TextMarkupAnnotation extends PdfAnnotation {
  const TextMarkupAnnotation({
    required super.id,
    required super.pageNumber,
    required super.colorValue,
    required super.opacity,
    required super.createdAt,
    super.modifiedAt,
    super.author,
    super.comment,
    required this.markupKind,
    required this.rects,
    this.quotedText = '',
  });

  final TextMarkupKind markupKind;
  final List<NormRect> rects;

  /// The page text covered by the markup.
  final String quotedText;

  @override
  String get typeLabel => markupKind.label;

  @override
  IconData get icon => switch (markupKind) {
    TextMarkupKind.highlight => Icons.border_color_rounded,
    TextMarkupKind.underline => Icons.format_underlined_rounded,
    TextMarkupKind.strikethrough => Icons.strikethrough_s_rounded,
  };

  @override
  String get summaryText {
    if (quotedText.trim().isNotEmpty) return quotedText.trim();
    if (comment.trim().isNotEmpty) return comment.trim();
    return '${markupKind.label}（${rects.length} 处）';
  }

  @override
  Rect get bounds => _union(rects.map((r) => r.asRect));

  @override
  bool get movable => false;

  @override
  TextMarkupAnnotation copyWithCommon({
    int? colorValue,
    double? opacity,
    String? comment,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
  }) => copyWith(
    colorValue: colorValue,
    opacity: opacity,
    comment: comment,
    modifiedAt: modifiedAt,
    author: author,
    pageNumber: pageNumber,
  );

  TextMarkupAnnotation copyWith({
    int? colorValue,
    double? opacity,
    String? comment,
    String? quotedText,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
    TextMarkupKind? markupKind,
    List<NormRect>? rects,
  }) {
    return TextMarkupAnnotation(
      id: id,
      pageNumber: pageNumber ?? this.pageNumber,
      colorValue: colorValue ?? this.colorValue,
      opacity: opacity ?? this.opacity,
      createdAt: createdAt,
      modifiedAt: modifiedAt ?? this.modifiedAt,
      author: author ?? this.author,
      comment: comment ?? this.comment,
      markupKind: markupKind ?? this.markupKind,
      rects: rects ?? this.rects,
      quotedText: quotedText ?? this.quotedText,
    );
  }

  @override
  TextMarkupAnnotation translated(double dx, double dy) =>
      copyWith(rects: rects.map((r) => r.translate(dx, dy)).toList());

  @override
  Map<String, dynamic> toJson() => {
    ..._baseJson('textMarkup'),
    'markupKind': markupKind.name,
    'rects': rects.map((e) => e.toJson()).toList(),
    'quotedText': quotedText,
  };

  factory TextMarkupAnnotation.fromJson(Map<String, dynamic> json) => TextMarkupAnnotation(
    id: json['id'] as String,
    pageNumber: (json['pageNumber'] as num).toInt(),
    colorValue: (json['colorValue'] as num).toInt(),
    opacity: (json['opacity'] as num).toDouble(),
    createdAt: _date(json['createdAt']),
    modifiedAt: DateTime.tryParse(json['modifiedAt'] as String? ?? ''),
    author: json['author'] as String? ?? '',
    // `note` is the pre-2.0 key for the comment.
    comment: json['comment'] as String? ?? json['note'] as String? ?? '',
    markupKind: TextMarkupKind.fromName(json['markupKind'] as String?),
    rects: (json['rects'] as List<dynamic>? ?? const [])
        .map((e) => NormRect.fromJson(e as Map<String, dynamic>))
        .toList(),
    quotedText: json['quotedText'] as String? ?? '',
  );
}

/// Freehand ink stroke (pen, or translucent marker).
@immutable
class InkAnnotation extends PdfAnnotation {
  const InkAnnotation({
    required super.id,
    required super.pageNumber,
    required super.colorValue,
    required super.opacity,
    required super.createdAt,
    super.modifiedAt,
    super.author,
    super.comment,
    required this.points,
    required this.strokeWidth,
    this.isHighlighter = false,
  });

  final List<NormPoint> points;

  /// Width in reference units where the page is 600 wide.
  final double strokeWidth;
  final bool isHighlighter;

  bool get hasPressure => points.any((p) => (p.pressure - 1.0).abs() > 0.02);

  @override
  String get typeLabel => isHighlighter ? '荧光笔' : '手写';

  @override
  IconData get icon => isHighlighter ? Icons.brush_rounded : Icons.draw_rounded;

  @override
  String get summaryText => comment.trim().isNotEmpty ? comment.trim() : '$typeLabel笔迹';

  @override
  Rect get bounds {
    if (points.isEmpty) return Rect.zero;
    var minX = points.first.x, maxX = points.first.x, minY = points.first.y, maxY = points.first.y;
    for (final p in points) {
      minX = math.min(minX, p.x);
      maxX = math.max(maxX, p.x);
      minY = math.min(minY, p.y);
      maxY = math.max(maxY, p.y);
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  @override
  InkAnnotation copyWithCommon({
    int? colorValue,
    double? opacity,
    String? comment,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
  }) => copyWith(
    colorValue: colorValue,
    opacity: opacity,
    comment: comment,
    modifiedAt: modifiedAt,
    author: author,
    pageNumber: pageNumber,
  );

  InkAnnotation copyWith({
    int? colorValue,
    double? opacity,
    String? comment,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
    List<NormPoint>? points,
    double? strokeWidth,
  }) => InkAnnotation(
    id: id,
    pageNumber: pageNumber ?? this.pageNumber,
    colorValue: colorValue ?? this.colorValue,
    opacity: opacity ?? this.opacity,
    createdAt: createdAt,
    modifiedAt: modifiedAt ?? this.modifiedAt,
    author: author ?? this.author,
    comment: comment ?? this.comment,
    points: points ?? this.points,
    strokeWidth: strokeWidth ?? this.strokeWidth,
    isHighlighter: isHighlighter,
  );

  @override
  InkAnnotation translated(double dx, double dy) =>
      copyWith(points: points.map((p) => p.translate(dx, dy)).toList());

  @override
  Map<String, dynamic> toJson() => {
    ..._baseJson('ink'),
    'points': points.map((e) => e.toJson()).toList(),
    'strokeWidth': strokeWidth,
    'isHighlighter': isHighlighter,
  };

  factory InkAnnotation.fromJson(Map<String, dynamic> json) => InkAnnotation(
    id: json['id'] as String,
    pageNumber: (json['pageNumber'] as num).toInt(),
    colorValue: (json['colorValue'] as num).toInt(),
    opacity: (json['opacity'] as num).toDouble(),
    createdAt: _date(json['createdAt']),
    modifiedAt: DateTime.tryParse(json['modifiedAt'] as String? ?? ''),
    author: json['author'] as String? ?? '',
    comment: json['comment'] as String? ?? '',
    points: (json['points'] as List<dynamic>? ?? const [])
        .map((e) => NormPoint.fromJson(e as Map<String, dynamic>))
        .toList(),
    strokeWidth: (json['strokeWidth'] as num?)?.toDouble() ?? 3.0,
    isHighlighter: json['isHighlighter'] as bool? ?? false,
  );
}

/// Vector shape (rectangle, rounded box, ellipse, line, arrow).
@immutable
class ShapeAnnotation extends PdfAnnotation {
  const ShapeAnnotation({
    required super.id,
    required super.pageNumber,
    required super.colorValue,
    required super.opacity,
    required super.createdAt,
    super.modifiedAt,
    super.author,
    super.comment,
    required this.shapeKind,
    required this.start,
    required this.end,
    required this.strokeWidth,
    this.filled = false,
  });

  final AnnotationShapeKind shapeKind;
  final NormPoint start;
  final NormPoint end;
  final double strokeWidth;
  final bool filled;

  @override
  String get typeLabel => shapeKind.label;

  @override
  IconData get icon => shapeKind.icon;

  @override
  String get summaryText => comment.trim().isNotEmpty ? comment.trim() : '${shapeKind.label}标注';

  @override
  Rect get bounds => Rect.fromPoints(Offset(start.x, start.y), Offset(end.x, end.y));

  @override
  ShapeAnnotation copyWithCommon({
    int? colorValue,
    double? opacity,
    String? comment,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
  }) => copyWith(
    colorValue: colorValue,
    opacity: opacity,
    comment: comment,
    modifiedAt: modifiedAt,
    author: author,
    pageNumber: pageNumber,
  );

  ShapeAnnotation copyWith({
    int? colorValue,
    double? opacity,
    String? comment,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
    NormPoint? start,
    NormPoint? end,
    bool? filled,
    double? strokeWidth,
  }) => ShapeAnnotation(
    id: id,
    pageNumber: pageNumber ?? this.pageNumber,
    colorValue: colorValue ?? this.colorValue,
    opacity: opacity ?? this.opacity,
    createdAt: createdAt,
    modifiedAt: modifiedAt ?? this.modifiedAt,
    author: author ?? this.author,
    comment: comment ?? this.comment,
    shapeKind: shapeKind,
    start: start ?? this.start,
    end: end ?? this.end,
    strokeWidth: strokeWidth ?? this.strokeWidth,
    filled: filled ?? this.filled,
  );

  @override
  ShapeAnnotation translated(double dx, double dy) =>
      copyWith(start: start.translate(dx, dy), end: end.translate(dx, dy));

  @override
  Map<String, dynamic> toJson() => {
    ..._baseJson('shape'),
    'shapeKind': shapeKind.name,
    'start': start.toJson(),
    'end': end.toJson(),
    'strokeWidth': strokeWidth,
    'filled': filled,
  };

  factory ShapeAnnotation.fromJson(Map<String, dynamic> json) => ShapeAnnotation(
    id: json['id'] as String,
    pageNumber: (json['pageNumber'] as num).toInt(),
    colorValue: (json['colorValue'] as num).toInt(),
    opacity: (json['opacity'] as num).toDouble(),
    createdAt: _date(json['createdAt']),
    modifiedAt: DateTime.tryParse(json['modifiedAt'] as String? ?? ''),
    author: json['author'] as String? ?? '',
    comment: json['comment'] as String? ?? '',
    shapeKind: AnnotationShapeKind.fromName(json['shapeKind'] as String?),
    start: NormPoint.fromJson(json['start'] as Map<String, dynamic>),
    end: NormPoint.fromJson(json['end'] as Map<String, dynamic>),
    strokeWidth: (json['strokeWidth'] as num?)?.toDouble() ?? 2.5,
    filled: json['filled'] as bool? ?? false,
  );
}

/// A pinned note on the page.
@immutable
class StickyNoteAnnotation extends PdfAnnotation {
  const StickyNoteAnnotation({
    required super.id,
    required super.pageNumber,
    required super.colorValue,
    required super.opacity,
    required super.createdAt,
    super.modifiedAt,
    super.author,
    required this.position,
    this.title = '',
    required this.content,
    this.quotedText = '',
  });

  final NormPoint position;
  final String title;
  final String content;
  final String quotedText;

  @override
  String get comment => content;

  @override
  String get typeLabel => '便签';

  @override
  IconData get icon => Icons.sticky_note_2_rounded;

  @override
  String get summaryText {
    if (content.trim().isNotEmpty) return content.trim();
    if (title.trim().isNotEmpty) return title.trim();
    return '空白便签';
  }

  @override
  Rect get bounds => Rect.fromCenter(center: Offset(position.x, position.y), width: 0.04, height: 0.03);

  @override
  StickyNoteAnnotation copyWithCommon({
    int? colorValue,
    double? opacity,
    String? comment,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
  }) => copyWith(
    colorValue: colorValue,
    content: comment,
    modifiedAt: modifiedAt,
    author: author,
    pageNumber: pageNumber,
  );

  StickyNoteAnnotation copyWith({
    NormPoint? position,
    String? title,
    String? content,
    int? colorValue,
    String? quotedText,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
  }) => StickyNoteAnnotation(
    id: id,
    pageNumber: pageNumber ?? this.pageNumber,
    colorValue: colorValue ?? this.colorValue,
    opacity: opacity,
    createdAt: createdAt,
    modifiedAt: modifiedAt ?? this.modifiedAt,
    author: author ?? this.author,
    position: position ?? this.position,
    title: title ?? this.title,
    content: content ?? this.content,
    quotedText: quotedText ?? this.quotedText,
  );

  @override
  StickyNoteAnnotation translated(double dx, double dy) => copyWith(position: position.translate(dx, dy));

  @override
  Map<String, dynamic> toJson() => {
    ..._baseJson('stickyNote'),
    'position': position.toJson(),
    'title': title,
    'content': content,
    'quotedText': quotedText,
  };

  factory StickyNoteAnnotation.fromJson(Map<String, dynamic> json) => StickyNoteAnnotation(
    id: json['id'] as String,
    pageNumber: (json['pageNumber'] as num).toInt(),
    colorValue: (json['colorValue'] as num).toInt(),
    opacity: (json['opacity'] as num?)?.toDouble() ?? 1.0,
    createdAt: _date(json['createdAt']),
    modifiedAt: DateTime.tryParse(json['modifiedAt'] as String? ?? ''),
    author: json['author'] as String? ?? '',
    position: NormPoint.fromJson(json['position'] as Map<String, dynamic>),
    title: json['title'] as String? ?? '',
    content: json['content'] as String? ?? '',
    quotedText: json['quotedText'] as String? ?? '',
  );
}

/// Text typed directly onto the page.
@immutable
class TextBoxAnnotation extends PdfAnnotation {
  const TextBoxAnnotation({
    required super.id,
    required super.pageNumber,
    required super.colorValue,
    required super.opacity,
    required super.createdAt,
    super.modifiedAt,
    super.author,
    required this.position,
    required this.text,
    this.fontSize = 14.0,
    this.maxWidth = 0.36,
    this.hasBackground = true,
  });

  final NormPoint position;
  final String text;

  /// Font size in reference units where the page is 600 wide.
  final double fontSize;

  /// Maximum width as a fraction of the page width.
  final double maxWidth;
  final bool hasBackground;

  @override
  String get comment => text;

  @override
  String get typeLabel => '文本框';

  @override
  IconData get icon => Icons.text_fields_rounded;

  @override
  String get summaryText => text.trim().isNotEmpty ? text.trim() : '空白文本框';

  @override
  Rect get bounds {
    final lines = math.max(1, text.split('\n').length);
    return Rect.fromLTWH(position.x, position.y, maxWidth, (fontSize * 1.4 * lines + 10) / 800);
  }

  @override
  TextBoxAnnotation copyWithCommon({
    int? colorValue,
    double? opacity,
    String? comment,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
  }) => copyWith(
    colorValue: colorValue,
    text: comment,
    modifiedAt: modifiedAt,
    author: author,
    pageNumber: pageNumber,
  );

  TextBoxAnnotation copyWith({
    NormPoint? position,
    String? text,
    double? fontSize,
    int? colorValue,
    bool? hasBackground,
    DateTime? modifiedAt,
    String? author,
    int? pageNumber,
    double? maxWidth,
  }) => TextBoxAnnotation(
    id: id,
    pageNumber: pageNumber ?? this.pageNumber,
    colorValue: colorValue ?? this.colorValue,
    opacity: opacity,
    createdAt: createdAt,
    modifiedAt: modifiedAt ?? this.modifiedAt,
    author: author ?? this.author,
    position: position ?? this.position,
    text: text ?? this.text,
    fontSize: fontSize ?? this.fontSize,
    maxWidth: maxWidth ?? this.maxWidth,
    hasBackground: hasBackground ?? this.hasBackground,
  );

  @override
  TextBoxAnnotation translated(double dx, double dy) => copyWith(position: position.translate(dx, dy));

  @override
  Map<String, dynamic> toJson() => {
    ..._baseJson('textBox'),
    'position': position.toJson(),
    'text': text,
    'fontSize': fontSize,
    'maxWidth': maxWidth,
    'hasBackground': hasBackground,
  };

  factory TextBoxAnnotation.fromJson(Map<String, dynamic> json) => TextBoxAnnotation(
    id: json['id'] as String,
    pageNumber: (json['pageNumber'] as num).toInt(),
    colorValue: (json['colorValue'] as num).toInt(),
    opacity: (json['opacity'] as num?)?.toDouble() ?? 1.0,
    createdAt: _date(json['createdAt']),
    modifiedAt: DateTime.tryParse(json['modifiedAt'] as String? ?? ''),
    author: json['author'] as String? ?? '',
    position: NormPoint.fromJson(json['position'] as Map<String, dynamic>),
    text: json['text'] as String? ?? '',
    fontSize: (json['fontSize'] as num?)?.toDouble() ?? 14.0,
    maxWidth: (json['maxWidth'] as num?)?.toDouble() ?? 0.36,
    hasBackground: json['hasBackground'] as bool? ?? true,
  );
}

/// An annotation found in the PDF that was not made by Lumina (e.g. Acrobat,
/// WPS, Preview). Shown read-only and included in Markdown exports.
@immutable
class ForeignAnnotation {
  const ForeignAnnotation({
    required this.pageNumber,
    required this.subtype,
    required this.contents,
    required this.author,
    required this.bounds,
    required this.quads,
    this.colorValue,
    this.modified,
  });

  final int pageNumber;
  final String subtype;
  final String contents;
  final String author;

  /// Normalised bounds on the displayed page.
  final Rect bounds;

  /// Normalised quadrilaterals for text markup (as axis-aligned rects).
  final List<Rect> quads;
  final int? colorValue;
  final String? modified;

  String get typeLabel => switch (subtype) {
    'Highlight' => '高亮',
    'Underline' => '下划线',
    'StrikeOut' => '删除线',
    'Squiggly' => '波浪线',
    'Text' => '便签',
    'FreeText' => '文本框',
    'Ink' => '手写',
    'Square' => '矩形',
    'Circle' => '椭圆',
    'Line' => '直线',
    'Polygon' => '多边形',
    'PolyLine' => '折线',
    'Stamp' => '图章',
    'Caret' => '插入符',
    _ => subtype,
  };

  bool get isTextMarkup => const {'Highlight', 'Underline', 'StrikeOut', 'Squiggly'}.contains(subtype);
}
