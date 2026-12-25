import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../design/colors.dart';
import '../design/controls.dart';
import '../design/motion.dart';
import '../design/overlays.dart';
import '../design/surface.dart';
import '../models/translation.dart';
import '../services/system_proxy.dart';
import '../services/translation_service.dart';
import '../state/translation_controller.dart';

/// Opens a glass menu of target languages beside [anchor].
Future<TranslationLanguage?> pickTranslationLanguage(
  BuildContext anchor, {
  required TranslationLanguage current,
  GlassMenuDrag? drag,
}) => showGlassMenu<TranslationLanguage>(
  context: anchor,
  anchor: globalRectOf(anchor),
  drag: drag,
  width: 200,
  entries: [for (final l in TranslationLanguage.values) MenuItem(value: l, label: l.label, checked: l == current)],
);

/// The service, key, model and proxy, as a glass dialog. Changes are kept
/// only when saved; "测试连接" tries what is typed.
Future<void> showTranslationSetup(BuildContext context, TranslationController controller) => showGlassDialog<void>(
  context: context,
  maxWidth: 500,
  builder: (_) => _SetupForm(controller: controller),
);

class _SetupForm extends StatefulWidget {
  const _SetupForm({required this.controller});

  final TranslationController controller;

  @override
  State<_SetupForm> createState() => _SetupFormState();
}

class _SetupFormState extends State<_SetupForm> {
  TranslationController get c => widget.controller;
  late final _key = TextEditingController();
  late final _base = TextEditingController(text: c.settings.baseUrl);
  late final _model = TextEditingController(text: c.settings.model);
  late final _proxy = TextEditingController(text: c.settings.proxy);
  late TranslationProxyMode _proxyMode = c.settings.proxyMode;
  bool _obscure = true, _testing = false, _listing = false;
  String? _status;
  bool _ok = false;
  String? _systemProxy;
  bool _keyEdited = false;

  @override
  void initState() {
    super.initState();
    _systemProxy = SystemProxy.describe();
    _key.addListener(() => _keyEdited = true);
  }

  @override
  void dispose() {
    _key.dispose();
    _base.dispose();
    _model.dispose();
    _proxy.dispose();
    super.dispose();
  }

  String get _typedKey => _keyEdited ? _key.text.trim() : c.endpoint.apiKey;

  TranslationEndpoint get _endpoint => TranslationEndpoint(
    baseUrl: _base.text.trim().isEmpty ? TranslationSettings.defaultBaseUrl : _base.text.trim(),
    apiKey: _typedKey,
    model: _model.text.trim().isEmpty ? TranslationSettings.defaultModel : _model.text.trim(),
    proxyMode: _proxyMode,
    proxy: _proxy.text.trim(),
  );

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _status = null;
    });
    final failure = await c.testConnection(_endpoint);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _ok = failure == null;
      _status = failure == null ? '连接成功，可以开始翻译' : failure.toString();
    });
  }

  Future<void> _pickModel(BuildContext anchor) async {
    setState(() {
      _listing = true;
      _status = null;
    });
    List<String> models;
    try {
      models = await c.listModels(_endpoint);
    } on TranslationException catch (e) {
      if (mounted) {
        setState(() {
          _listing = false;
          _ok = false;
          _status = e.toString();
        });
      }
      return;
    }
    if (!mounted || !anchor.mounted) return;
    setState(() => _listing = false);
    if (models.isEmpty) {
      setState(() {
        _ok = false;
        _status = '这个服务没有列出可用的模型，请直接填写模型名称';
      });
      return;
    }
    final current = _model.text.trim();
    final picked = await showGlassMenu<String>(
      context: anchor,
      anchor: globalRectOf(anchor),
      width: 260,
      entries: [for (final id in models.take(40)) MenuItem(value: id, label: id, checked: id == current)],
    );
    if (picked != null && mounted) setState(() => _model.text = picked);
  }

  Future<void> _save() async {
    final navigator = Navigator.of(context);
    await c.updateSettings(
      (s) => s.copyWith(
        baseUrl: _base.text.trim(),
        model: _model.text.trim(),
        proxyMode: _proxyMode,
        proxy: _proxy.text.trim(),
      ),
    );
    if (_keyEdited) {
      try {
        await c.setApiKey(_key.text);
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _ok = false;
          _status = '无法保存 API Key：$e';
        });
        return;
      }
    }
    navigator.pop();
  }

  InputDecoration _field(String hint, {Widget? suffix}) =>
      InputDecoration(hintText: hint, isDense: true, suffixIcon: suffix);

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 6),
    child: Text(text, style: context.text.labelLarge?.copyWith(fontWeight: FontWeight.w600)),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final hasSavedKey = c.hasKey;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const IconWell(icon: Icons.translate_rounded, size: 38),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('翻译服务', style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                    Text('OpenAI，或兼容 OpenAI 接口的服务（中转、DeepSeek 等）', style: context.text.bodySmall),
                  ],
                ),
              ),
            ],
          ),
          _label('API Key'),
          TextField(
            key: const ValueKey('translation-key-field'),
            controller: _key,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            decoration: _field(
              hasSavedKey ? '已保存 ${c.maskedKey}（留空则不修改）' : 'sk-…',
              suffix: IconButton(
                tooltip: _obscure ? '显示' : '隐藏',
                icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          _label('接口地址'),
          TextField(
            controller: _base,
            autocorrect: false,
            keyboardType: TextInputType.url,
            decoration: _field(TranslationSettings.defaultBaseUrl),
          ),
          _label('模型'),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _model,
                  autocorrect: false,
                  decoration: _field(TranslationSettings.defaultModel),
                ),
              ),
              const SizedBox(width: 8),
              Builder(
                builder: (anchor) => PillButton(
                  label: _listing ? '读取中…' : '选择',
                  icon: Icons.expand_more_rounded,
                  style: PillStyle.tonal,
                  compact: true,
                  onPressed: _listing ? null : () => _pickModel(anchor),
                ),
              ),
            ],
          ),
          _label('网络代理'),
          SegmentedControl<TranslationProxyMode>(
            height: 36,
            segments: [for (final m in TranslationProxyMode.values) Segment(m, m.label)],
            selected: _proxyMode,
            onChanged: (m) => setState(() => _proxyMode = m),
          ),
          const SizedBox(height: 8),
          if (_proxyMode == TranslationProxyMode.custom)
            TextField(controller: _proxy, autocorrect: false, decoration: _field('127.0.0.1:7890（HTTP 代理）'))
          else
            Text(
              _proxyMode == TranslationProxyMode.direct
                  ? '不经过代理，直接连接接口地址。'
                  : _systemProxy == null
                  ? '未检测到系统代理，将直接连接。${(Platform.isWindows || Platform.isMacOS) ? '开启 Clash 等工具的「系统代理」后会自动使用。' : ''}'
                  : '正在使用系统代理 $_systemProxy',
              style: context.text.bodySmall,
            ),
          if (_status != null) ...[
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                  size: 18,
                  color: _ok ? context.colors.success : scheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _status!,
                    key: const ValueKey('translation-setup-status'),
                    style: context.text.bodySmall?.copyWith(color: _ok ? null : scheme.error),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 18),
          Row(
            children: [
              PillButton(
                label: _testing ? '正在测试…' : '测试连接',
                icon: Icons.network_check_rounded,
                style: PillStyle.plain,
                compact: true,
                onPressed: _testing || _typedKey.isEmpty ? null : _test,
              ),
              const Spacer(),
              PillButton(
                label: '取消',
                style: PillStyle.plain,
                compact: true,
                onPressed: () => Navigator.of(context).pop(),
              ),
              const SizedBox(width: 8),
              PillButton(label: '保存', compact: true, onPressed: _save),
            ],
          ),
        ],
      ),
    );
  }
}

/// The settings page's translation section.
class TranslationSettingsSection extends StatelessWidget {
  const TranslationSettingsSection({super.key, required this.controller, this.titlePadding});

  final TranslationController controller;
  final EdgeInsetsGeometry? titlePadding;

  static const _rowPad = EdgeInsets.symmetric(horizontal: 18, vertical: 16);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = controller.settings;
        final host = TranslationEndpoint.of(s, '').resolve('').host;
        return GroupedSection(
          title: '翻译',
          titlePadding: titlePadding,
          dividerIndent: 68,
          footer:
              '划词翻译使用你自己的 OpenAI API Key（或兼容服务），选中的文字会发送给该服务。'
              'Key 只保存在本机${Platform.isWindows ? '，并由 Windows 加密' : (Platform.isMacOS ? '（仅当前用户可读）' : '')}，不会写入偏好设置或备份。',
          children: [
            GroupRow(
              key: const ValueKey('translation-service-row'),
              icon: Icons.key_rounded,
              title: '翻译服务',
              subtitle: controller.hasKey
                  ? '${s.effectiveModel} · $host · ${controller.maskedKey}'
                  : '未填写 API Key，点此设置',
              padding: _rowPad,
              minHeight: 66,
              onTap: () => showTranslationSetup(context, controller),
            ),
            Builder(
              builder: (anchor) => GroupRow(
                icon: Icons.translate_rounded,
                title: '翻译为',
                padding: _rowPad,
                minHeight: 62,
                trailing: Text(s.target.label, style: context.text.bodyMedium?.copyWith(color: context.scheme.primary)),
                showChevron: true,
                onTap: () async {
                  final l = await pickTranslationLanguage(anchor, current: s.target);
                  if (l != null) unawaited(controller.updateSettings((s) => s.copyWith(target: l)));
                },
              ),
            ),
            Builder(
              builder: (anchor) => GroupRow(
                icon: Icons.swap_horiz_rounded,
                title: '原文已是${s.target.label}时',
                subtitle: '改为翻译成另一种语言',
                padding: _rowPad,
                minHeight: 66,
                trailing: Text(
                  s.secondary.label,
                  style: context.text.bodyMedium?.copyWith(color: context.scheme.primary),
                ),
                showChevron: true,
                onTap: () async {
                  final l = await pickTranslationLanguage(anchor, current: s.secondary);
                  if (l != null) unawaited(controller.updateSettings((s) => s.copyWith(secondary: l)));
                },
              ),
            ),
            GroupRow(
              key: const ValueKey('translation-requirements-row'),
              icon: Icons.tune_rounded,
              title: '翻译要求',
              subtitle: s.instructions.trim().isEmpty ? '未设置：可指定语气、所属领域与格式' : s.instructions.trim().split('\n').first,
              padding: _rowPad,
              minHeight: 66,
              onTap: () => showTranslationRequirements(context, controller),
            ),
            GroupRow(
              key: const ValueKey('translation-glossary-row'),
              icon: Icons.menu_book_rounded,
              title: '术语表',
              subtitle: s.glossary.isEmpty
                  ? '未设置：为专业词汇指定译法'
                  : '${s.glossary.length} 条 · ${s.glossary.take(3).map((e) => '${e.term} → ${e.translation}').join('，')}',
              padding: _rowPad,
              minHeight: 66,
              onTap: () => showGlossaryEditor(context, controller),
            ),
            GroupRow(
              icon: Icons.ads_click_rounded,
              title: '划词即译',
              subtitle: '在 PDF 中选中文字后自动弹出翻译',
              padding: _rowPad,
              minHeight: 66,
              trailing: AppSwitch(
                value: s.autoTranslate,
                onChanged: (v) => controller.updateSettings((s) => s.copyWith(autoTranslate: v)),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Standing requirements for every translation, with presets to tap in.
Future<void> showTranslationRequirements(BuildContext context, TranslationController controller) =>
    showGlassDialog<void>(
      context: context,
      maxWidth: 520,
      builder: (_) => _RequirementsForm(controller: controller),
    );

class _RequirementsForm extends StatefulWidget {
  const _RequirementsForm({required this.controller});

  final TranslationController controller;

  @override
  State<_RequirementsForm> createState() => _RequirementsFormState();
}

class _RequirementsFormState extends State<_RequirementsForm> {
  late final _text = TextEditingController(text: widget.controller.settings.instructions)..addListener(_changed);

  void _changed() => setState(() {});

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  bool _has(TranslationPreset p) => _text.text.contains(p.text);

  /// Adds the preset on a line of its own, or takes it out again.
  void _toggle(TranslationPreset p) {
    final lines = _text.text.split('\n').where((l) => l.trim().isNotEmpty).toList();
    if (_has(p)) {
      lines.removeWhere((l) => l.contains(p.text));
      final rest = lines.map((l) => l.replaceAll(p.text, '').trim()).where((l) => l.isNotEmpty);
      _text.text = rest.join('\n');
    } else {
      lines.add(p.text);
      _text.text = lines.join('\n');
    }
    _text.selection = TextSelection.collapsed(offset: _text.text.length);
    lightHaptic();
  }

  Future<void> _save() async {
    final navigator = Navigator.of(context);
    await widget.controller.updateSettings((s) => s.copyWith(instructions: _text.text.trim()));
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DialogTitle(icon: Icons.tune_rounded, title: '翻译要求', subtitle: '每次翻译都会附上的固定要求：语气、所属领域、格式习惯。'),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in TranslationPreset.values)
                _PresetChip(
                  key: ValueKey('preset-${p.name}'),
                  label: p.label,
                  selected: _has(p),
                  onTap: () => _toggle(p),
                ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('translation-requirements-field'),
            controller: _text,
            minLines: 4,
            maxLines: 9,
            maxLength: 800,
            decoration: const InputDecoration(hintText: '例如：这是一篇计算机图形学论文；缩写保留英文；语气正式。', alignLabelWithHint: true),
          ),
          Text(
            '要求会和术语表一起发给翻译服务；与「只输出译文」等基本规则冲突的部分会被忽略。',
            style: context.text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              PillButton(
                label: '清空',
                style: PillStyle.plain,
                compact: true,
                onPressed: _text.text.isEmpty ? null : () => _text.clear(),
              ),
              const Spacer(),
              PillButton(
                label: '取消',
                style: PillStyle.plain,
                compact: true,
                onPressed: () => Navigator.of(context).pop(),
              ),
              const SizedBox(width: 8),
              PillButton(label: '保存', compact: true, onPressed: _save),
            ],
          ),
        ],
      ),
    );
  }
}

/// The glossary: terms and the translations they must get. Edited as a
/// list, or as `term = translation` lines; kept only when saved.
Future<void> showGlossaryEditor(BuildContext context, TranslationController controller, {GlossaryEntry? draft}) =>
    showGlassDialog<void>(
      context: context,
      maxWidth: 540,
      builder: (_) => _GlossaryForm(controller: controller, draft: draft),
    );

class _GlossaryForm extends StatefulWidget {
  const _GlossaryForm({required this.controller, this.draft});

  final TranslationController controller;
  final GlossaryEntry? draft;

  @override
  State<_GlossaryForm> createState() => _GlossaryFormState();
}

class _GlossaryFormState extends State<_GlossaryForm> {
  late List<GlossaryEntry> _entries = List.of(widget.controller.settings.glossary);
  late final _term = TextEditingController(text: widget.draft?.term ?? '');
  late final _translation = TextEditingController(text: widget.draft?.translation ?? '');
  final _filter = TextEditingController();
  final _bulk = TextEditingController();
  final _termFocus = FocusNode();
  bool _lines = false;

  @override
  void initState() {
    super.initState();
    for (final c in [_term, _translation, _filter]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    for (final c in [_term, _translation, _filter, _bulk]) {
      c.dispose();
    }
    _termFocus.dispose();
    super.dispose();
  }

  GlossaryEntry get _typed => GlossaryEntry(_term.text.trim(), _translation.text.trim());

  int _indexOf(String term) => _entries.indexWhere((e) => e.term.trim().toLowerCase() == term.trim().toLowerCase());

  void _add() {
    final entry = _typed;
    if (!entry.isValid) return;
    setState(() {
      final at = _indexOf(entry.term);
      if (at >= 0) {
        _entries[at] = entry;
      } else {
        _entries = [entry, ..._entries];
      }
      _term.clear();
      _translation.clear();
    });
    _termFocus.requestFocus();
    lightHaptic();
  }

  void _setLines(bool lines) {
    setState(() {
      if (lines) {
        _bulk.text = GlossaryEntry.toLines(_entries);
      } else {
        _entries = GlossaryEntry.parseLines(_bulk.text);
      }
      _lines = lines;
    });
  }

  Future<void> _save() async {
    final navigator = Navigator.of(context);
    final entries = _lines ? GlossaryEntry.parseLines(_bulk.text) : _entries;
    // The last spelling of a term wins.
    final seen = <String>{};
    final unique = [
      for (final e in entries.reversed)
        if (seen.add(e.term.trim().toLowerCase())) e,
    ].reversed.toList();
    await widget.controller.updateSettings((s) => s.copyWith(glossary: unique));
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final q = _filter.text.trim().toLowerCase();
    final shown = q.isEmpty
        ? _entries
        : _entries.where((e) => e.term.toLowerCase().contains(q) || e.translation.toLowerCase().contains(q)).toList();
    final replacing = _term.text.trim().isNotEmpty && _indexOf(_term.text) >= 0;
    final height = MediaQuery.sizeOf(context).height;
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DialogTitle(icon: Icons.menu_book_rounded, title: '术语表', subtitle: '为专业词汇指定译法。选中的文字里出现这些词时，会要求按这里的译法翻译。'),
          const SizedBox(height: 14),
          AnimatedSwitcher(
            duration: Motion.reduced(context) ? Duration.zero : Motion.short,
            child: _lines
                ? Column(
                    key: const ValueKey('glossary-lines'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        key: const ValueKey('glossary-bulk-field'),
                        controller: _bulk,
                        minLines: 8,
                        maxLines: 14,
                        style: context.text.bodyMedium?.copyWith(height: 1.5),
                        decoration: const InputDecoration(hintText: 'refraction = 折射\nshader = 着色器\n# 以 # 开头的行会被忽略'),
                      ),
                      const SizedBox(height: 6),
                      Text('每行一条：术语 = 译法（也可以用 →、: 或 Tab 分隔）。', style: context.text.bodySmall),
                    ],
                  )
                : Column(
                    key: const ValueKey('glossary-list'),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('glossary-term-field'),
                              controller: _term,
                              focusNode: _termFocus,
                              autofocus: widget.draft == null,
                              textInputAction: TextInputAction.next,
                              decoration: const InputDecoration(hintText: '术语，如 refraction', isDense: true),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Icon(Icons.arrow_forward_rounded, size: 18, color: scheme.onSurfaceVariant),
                          ),
                          Expanded(
                            child: TextField(
                              key: const ValueKey('glossary-translation-field'),
                              controller: _translation,
                              autofocus: widget.draft != null,
                              decoration: const InputDecoration(hintText: '译法，如 折射', isDense: true),
                              onSubmitted: (_) => _add(),
                            ),
                          ),
                          const SizedBox(width: 8),
                          PillButton(
                            key: const ValueKey('glossary-add'),
                            label: replacing ? '更新' : '添加',
                            icon: replacing ? Icons.check_rounded : Icons.add_rounded,
                            compact: true,
                            onPressed: _typed.isValid ? _add : null,
                          ),
                        ],
                      ),
                      if (_entries.length > 8) ...[
                        const SizedBox(height: 10),
                        TextField(
                          controller: _filter,
                          decoration: const InputDecoration(
                            hintText: '筛选术语',
                            isDense: true,
                            prefixIcon: Icon(Icons.search_rounded, size: 18),
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: (height * .38).clamp(120.0, 360.0)),
                        child: shown.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.symmetric(vertical: 22),
                                child: Text(
                                  _entries.isEmpty ? '还没有术语。添加后，翻译会按这里的译法处理这些词。' : '没有匹配的术语',
                                  textAlign: TextAlign.center,
                                  style: context.text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                              )
                            : ListView.builder(
                                shrinkWrap: true,
                                itemCount: shown.length,
                                itemBuilder: (context, i) {
                                  final e = shown[i];
                                  return _GlossaryRow(
                                    key: ValueKey('glossary-row-${e.term}'),
                                    entry: e,
                                    onEdit: () {
                                      _term.text = e.term;
                                      _translation.text = e.translation;
                                    },
                                    onDelete: () => setState(() => _entries = [..._entries]..remove(e)),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              PillButton(
                key: const ValueKey('glossary-mode'),
                label: _lines ? '列表编辑' : '批量编辑',
                icon: _lines ? Icons.view_list_rounded : Icons.notes_rounded,
                style: PillStyle.plain,
                compact: true,
                onPressed: () => _setLines(!_lines),
              ),
              const Spacer(),
              PillButton(
                label: '取消',
                style: PillStyle.plain,
                compact: true,
                onPressed: () => Navigator.of(context).pop(),
              ),
              const SizedBox(width: 8),
              PillButton(key: const ValueKey('glossary-save'), label: '保存', compact: true, onPressed: _save),
            ],
          ),
        ],
      ),
    );
  }
}

class _GlossaryRow extends StatelessWidget {
  const _GlossaryRow({super.key, required this.entry, required this.onEdit, required this.onDelete});

  final GlossaryEntry entry;
  final VoidCallback onEdit, onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return InkWell(
      onTap: onEdit,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 4, 2, 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                entry.term,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            Icon(Icons.arrow_forward_rounded, size: 15, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                entry.translation,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.text.bodyMedium,
              ),
            ),
            IconButton(
              tooltip: '删除',
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              onPressed: onDelete,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

class _DialogTitle extends StatelessWidget {
  const _DialogTitle({required this.icon, required this.title, required this.subtitle});

  final IconData icon;
  final String title, subtitle;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      IconWell(icon: icon, size: 38),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            Text(subtitle, style: context.text.bodySmall),
          ],
        ),
      ),
    ],
  );
}

/// A requirement preset: tinted while it is part of the requirements.
class _PresetChip extends StatelessWidget {
  const _PresetChip({super.key, required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    return ElasticPress(
      onTap: onTap,
      pressedScale: 1.06,
      builder: (context, _) => AnimatedContainer(
        duration: Motion.reduced(context) ? Duration.zero : Motion.short,
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: ShapeDecoration(
          color: selected ? scheme.primary.withValues(alpha: .14) : context.colors.level(context.raisedSurfaceLevel),
          shape: StadiumBorder(
            side: BorderSide(color: selected ? scheme.primary.withValues(alpha: .6) : Colors.transparent),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSwitcher(
              duration: Motion.reduced(context) ? Duration.zero : Motion.short,
              transitionBuilder: (child, a) => ScaleTransition(scale: a, child: child),
              child: selected
                  ? Padding(
                      key: const ValueKey('on'),
                      padding: const EdgeInsets.only(right: 4),
                      child: Icon(Icons.check_rounded, size: 15, color: scheme.primary),
                    )
                  : const SizedBox(key: ValueKey('off')),
            ),
            Text(label, style: context.text.labelLarge?.copyWith(color: selected ? scheme.primary : null)),
          ],
        ),
      ),
    );
  }
}
