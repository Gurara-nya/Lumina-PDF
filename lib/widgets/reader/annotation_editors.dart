import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/colors.dart';
import '../../design/controls.dart';
import '../../design/overlays.dart';
import '../../design/shortcuts.dart';
import '../../design/tokens.dart';
import '../../models/annotation.dart';

class NoteDraft {
  const NoteDraft({required this.title, required this.content, required this.color});

  final String title;
  final String content;
  final Color color;
}

class TextBoxDraft {
  const TextBoxDraft({required this.text, required this.fontSize, required this.color, required this.background});

  final String text;
  final double fontSize;
  final Color color;
  final bool background;
}

/// Result wrapper: either a draft or a delete request.
class EditorResult<T> {
  const EditorResult.save(T this.value) : delete = false;
  const EditorResult.delete() : value = null, delete = true;

  final T? value;
  final bool delete;
}

Widget _header(BuildContext context, IconData icon, Color color, String title, String? trailing) {
  return Row(
    children: [
      Container(
        width: 36,
        height: 36,
        decoration: ShapeDecoration(color: color.withValues(alpha: 0.22), shape: Corners.shape(12)),
        child: Icon(icon, color: color, size: 20),
      ),
      const SizedBox(width: 12),
      Expanded(child: Text(title, style: context.text.titleMedium)),
      if (trailing != null) Text(trailing, style: context.text.labelMedium),
    ],
  );
}

Widget _quote(BuildContext context, String quote, Color color) {
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
    decoration: ShapeDecoration(color: context.colors.level(SurfaceLevel.block), shape: Corners.shape(14)),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(width: 3, height: 34, margin: const EdgeInsets.only(right: 10), decoration: ShapeDecoration(color: color, shape: const StadiumBorder())),
        Expanded(
          child: Text(quote, maxLines: 4, overflow: TextOverflow.ellipsis, style: context.text.bodySmall?.copyWith(fontStyle: FontStyle.italic, color: context.scheme.onSurface)),
        ),
      ],
    ),
  );
}

Widget _swatches(Color selected, ValueChanged<Color> onPick) {
  return Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (var i = 0; i < AnnotationColors.swatches.length; i++)
        ColorDot(
          color: AnnotationColors.swatches[i],
          selected: AnnotationColors.swatches[i].toARGB32() == selected.toARGB32(),
          tooltip: AnnotationColors.names[i],
          onTap: () => onPick(AnnotationColors.swatches[i]),
        ),
    ],
  );
}

Widget _actions(BuildContext context, {required bool canDelete, required VoidCallback onSave, String saveLabel = '保存'}) {
  return Row(
    children: [
      if (canDelete)
        PillButton(
          label: '删除',
          icon: Icons.delete_outline_rounded,
          style: PillStyle.plain,
          compact: true,
          onPressed: () => Navigator.of(context).pop(const EditorResult<Object>.delete()),
        ),
      const Spacer(),
      PillButton(label: '取消', style: PillStyle.tonal, compact: true, onPressed: () => Navigator.of(context).pop()),
      const SizedBox(width: 8),
      PillButton(label: saveLabel, compact: true, onPressed: onSave),
    ],
  );
}

Future<EditorResult<NoteDraft>?> showNoteEditor(
  BuildContext context, {
  StickyNoteAnnotation? existing,
  required Color initialColor,
  required int page,
  String quote = '',
}) async {
  final title = TextEditingController(text: existing?.title ?? '');
  final body = TextEditingController(text: existing?.content ?? '');
  var color = existing?.color ?? initialColor;
  final result = await showGlassDialog<Object>(
    context: context,
    maxWidth: 440,
    builder: (context) => StatefulBuilder(
      builder: (context, setLocal) {
        void save() => Navigator.of(context).pop(EditorResult.save(NoteDraft(title: title.text.trim(), content: body.text.trim(), color: color)));
        return CallbackShortcuts(
          bindings: AppShortcuts.primary(LogicalKeyboardKey.enter, save, apple: AppShortcuts.isApple(context)),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _header(context, Icons.chat_bubble_rounded, color, existing == null ? '新建便签' : '编辑便签', '第 $page 页'),
                if ((existing?.quotedText ?? quote).trim().isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _quote(context, (existing?.quotedText ?? quote).trim(), color),
                ],
                const SizedBox(height: 14),
                TextField(controller: title, decoration: const InputDecoration(hintText: '标题（可选）')),
                const SizedBox(height: 10),
                TextField(
                  controller: body,
                  autofocus: true,
                  minLines: 3,
                  maxLines: 8,
                  decoration: InputDecoration(
                    hintText: '写下想法、总结或审阅意见…（${AppShortcuts.label(context, 'Enter')} 保存）',
                  ),
                ),
                const SizedBox(height: 14),
                _swatches(color, (c) => setLocal(() => color = c)),
                const SizedBox(height: 18),
                _actions(context, canDelete: existing != null, onSave: save),
              ],
            ),
          ),
        );
      },
    ),
  );
  if (result is EditorResult) {
    if (result.delete) return const EditorResult.delete();
    final v = result.value;
    if (v is NoteDraft) return EditorResult.save(v);
  }
  return null;
}

Future<EditorResult<TextBoxDraft>?> showTextBoxEditor(
  BuildContext context, {
  TextBoxAnnotation? existing,
  required Color initialColor,
  required double initialFontSize,
}) async {
  final text = TextEditingController(text: existing?.text ?? '');
  var color = existing?.color ?? initialColor;
  var size = existing?.fontSize ?? initialFontSize;
  var bg = existing?.hasBackground ?? true;
  final result = await showGlassDialog<Object>(
    context: context,
    maxWidth: 440,
    builder: (context) => StatefulBuilder(
      builder: (context, setLocal) {
        void save() => Navigator.of(context).pop(EditorResult.save(TextBoxDraft(text: text.text, fontSize: size, color: color, background: bg)));
        return CallbackShortcuts(
          bindings: AppShortcuts.primary(LogicalKeyboardKey.enter, save, apple: AppShortcuts.isApple(context)),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _header(context, Icons.text_fields_rounded, color, existing == null ? '添加文字' : '编辑文字', null),
                const SizedBox(height: 14),
                TextField(
                  controller: text,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 6,
                  decoration: const InputDecoration(hintText: '直接显示在页面上的文字…'),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text('字号 ${size.round()}', style: context.text.labelLarge),
                    Expanded(child: Slider(value: size, min: 9, max: 40, onChanged: (v) => setLocal(() => size = v))),
                    Text('底色', style: context.text.labelLarge),
                    const SizedBox(width: 8),
                    AppSwitch(value: bg, onChanged: (v) => setLocal(() => bg = v)),
                  ],
                ),
                const SizedBox(height: 8),
                _swatches(color, (c) => setLocal(() => color = c)),
                const SizedBox(height: 18),
                _actions(context, canDelete: existing != null, onSave: save),
              ],
            ),
          ),
        );
      },
    ),
  );
  if (result is EditorResult) {
    if (result.delete) return const EditorResult.delete();
    final v = result.value;
    if (v is TextBoxDraft) return EditorResult.save(v);
  }
  return null;
}

/// Edits the free-form comment on any annotation.
Future<String?> showCommentEditor(
  BuildContext context,
  PdfAnnotation annotation, {
  String quote = '',
  bool composing = false,
}) => showGlassDialog<String>(
  context: context,
  maxWidth: 440,
  builder: (_) => _CommentEditor(annotation: annotation, quote: quote, composing: composing),
);

class _CommentEditor extends StatefulWidget {
  const _CommentEditor({required this.annotation, required this.quote, required this.composing});
  final PdfAnnotation annotation;
  final String quote;
  final bool composing;
  @override
  State<_CommentEditor> createState() => _CommentEditorState();
}

class _CommentEditorState extends State<_CommentEditor> {
  late final _input = TextEditingController(text: widget.annotation.comment);
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _save() {
    final note = _input.text.trim();
    if (!widget.composing || note.isNotEmpty) Navigator.of(context).pop(note);
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.annotation;
    final q = a is TextMarkupAnnotation && a.quotedText.trim().isNotEmpty ? a.quotedText.trim() : widget.quote.trim();
    return CallbackShortcuts(
      bindings: AppShortcuts.primary(LogicalKeyboardKey.enter, _save, apple: AppShortcuts.isApple(context)),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(
              context,
              Icons.mode_comment_outlined,
              a.color,
              widget.composing ? '写批注' : '${a.typeLabel}的批注',
              '第 ${a.pageNumber} 页',
            ),
            if (q.isNotEmpty) ...[const SizedBox(height: 12), _quote(context, q, a.color)],
            const SizedBox(height: 12),
            TextField(
              controller: _input,
              autofocus: true,
              minLines: 2,
              maxLines: 6,
              decoration: const InputDecoration(hintText: '写下你的批注…'),
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 4,
              children: [
                PillButton(
                  label: '取消',
                  style: PillStyle.tonal,
                  compact: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _input,
                  builder: (context, value, _) => PillButton(
                    label: '保存',
                    compact: true,
                    onPressed: !widget.composing || value.text.trim().isNotEmpty ? _save : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<int?> showJumpToPage(BuildContext context, {required int current, required int count}) async {
  var input = '$current';
  // Selected, so typing replaces the current page instead of appending to it.
  final field = TextEditingController(text: input)..selection = TextSelection(baseOffset: 0, extentOffset: input.length);
  final ok = await showAppAlert<bool>(
    context: context,
    title: '跳转到页面',
    message: '输入 1 – $count',
    content: TextFormField(
      controller: field,
      onChanged: (value) => input=value,
      autofocus: true,
      keyboardType: TextInputType.number,
      textAlign: TextAlign.center,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      onFieldSubmitted: (_) => Navigator.of(context, rootNavigator: true).pop(true),
    ),
    actions: const [AlertAction('取消', false), AlertAction('跳转', true, preferred: true)],
  );
  if (ok != true) return null;
  final v = int.tryParse(input.trim());
  return v?.clamp(1, count);
}
