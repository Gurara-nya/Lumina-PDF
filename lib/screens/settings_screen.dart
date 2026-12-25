import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show appBuildName, appBuildNumber;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../design/colors.dart';
import '../design/controls.dart';
import '../design/glass.dart';
import '../design/surface.dart';
import '../design/tokens.dart';
import '../models/document_session.dart';
import '../models/preferences.dart';
import '../state/app_controller.dart';
import '../widgets/translation_settings.dart';
import 'large_title.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.app});

  final AppController app;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _author = TextEditingController(text: widget.app.prefs.author);

  /// Each keystroke in the author field would otherwise rewrite every
  /// preference and rebuild the app's theme.
  Timer? _authorSave;

  AppController get app => widget.app;

  @override
  void dispose() {
    if (_authorSave?.isActive ?? false) {
      _authorSave!.cancel();
      final name = _author.text;
      app.updatePrefs((p) => p.copyWith(author: name));
    }
    _author.dispose();
    super.dispose();
  }

  void _update(AppPreferences Function(AppPreferences p) f) => app.updatePrefs(f);

  static const _sectionTitlePad = EdgeInsets.fromLTRB(6, 26, 6, 12);
  static const _firstSectionTitlePad = EdgeInsets.fromLTRB(6, 8, 6, 12);
  static const _rowPad = EdgeInsets.symmetric(horizontal: 18, vertical: 16);

  @override
  Widget build(BuildContext context) {
    final margin = Insets.page(context, maxContent: 940);
    return ListenableBuilder(
      listenable: app.settings,
      builder: (context, _) {
        final prefs = app.prefs;
        final wide = !context.isCompact;
        final appearance = <Widget>[
          GroupedSection(
            title: '外观',
            titlePadding: _firstSectionTitlePad,
            dividerIndent: 68,
            children: [
              _ControlRow(
                icon: Icons.brightness_6_outlined,
                title: '主题',
                control: SizedBox(
                  width: 228,
                  child: SegmentedControl<ThemeMode>(
                    height: 36,
                    segments: const [
                      Segment(ThemeMode.system, '系统'),
                      Segment(ThemeMode.light, '浅色'),
                      Segment(ThemeMode.dark, '深色'),
                    ],
                    selected: prefs.themeMode,
                    onChanged: (m) => _update((p) => p.copyWith(themeMode: m)),
                  ),
                ),
              ),
              GroupRow(
                icon: Icons.contrast_rounded,
                title: '纯黑深色',
                subtitle: 'OLED 屏幕更省电，夜读更沉浸',
                padding: _rowPad,
                minHeight: 66,
                trailing: AppSwitch(value: prefs.pureBlack, onChanged: (v) => _update((p) => p.copyWith(pureBlack: v))),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const IconWell(icon: Icons.palette_outlined, size: 34),
                        const SizedBox(width: 16),
                        Text('强调色', style: context.text.bodyLarge),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 14,
                      runSpacing: 12,
                      children: [
                        for (final a in AccentPreset.values)
                          ColorDot(
                            color: a.color,
                            size: 34,
                            tooltip: a.label,
                            selected: prefs.seed.toARGB32() == a.color.toARGB32(),
                            onTap: () => _update((p) => p.copyWith(seed: a.color)),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const IconWell(icon: Icons.format_color_fill_rounded, size: 34),
                        const SizedBox(width: 16),
                        Expanded(child: Text('配色风格', style: context.text.bodyLarge)),
                        Text(prefs.colorStyle.description, style: context.text.labelSmall),
                      ],
                    ),
                    const SizedBox(height: 16),
                    SegmentedControl<ColorStyle>(
                      height: 38,
                      segments: [for (final s in ColorStyle.values) Segment(s, s.label)],
                      selected: prefs.colorStyle,
                      onChanged: (s) => _update((p) => p.copyWith(colorStyle: s)),
                    ),
                  ],
                ),
              ),
            ],
          ),
          GroupedSection(
            title: '液态玻璃',
            titlePadding: _sectionTitlePad,
            dividerIndent: 68,
            footer: LiquidGlassEngine.refractionAvailable
                ? '当前设备支持真实光学折射（Impeller）。'
                : '当前渲染器不支持折射着色器，将以磨砂 + 鲜艳度呈现玻璃。Android 与 Apple Silicon macOS 默认支持；Windows 可用 --enable-impeller 启动。',
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('玻璃通透度', style: context.text.bodyLarge),
                    const SizedBox(height: 14),
                    SegmentedControl<GlassIntensity>(
                      height: 38,
                      segments: [for (final g in GlassIntensity.values) Segment(g, g.label)],
                      selected: prefs.glass,
                      onChanged: (g) => _update((p) => p.copyWith(glass: g)),
                    ),
                  ],
                ),
              ),
              GroupRow(
                icon: Icons.blur_on_rounded,
                title: '光学折射',
                subtitle: '玻璃边缘弯折背后的内容',
                padding: _rowPad,
                minHeight: 66,
                trailing: AppSwitch(
                  value: prefs.refraction && LiquidGlassEngine.refractionAvailable,
                  onChanged: LiquidGlassEngine.refractionAvailable ? (v) => _update((p) => p.copyWith(refraction: v)) : null,
                ),
              ),
            ],
          ),
        ];

        final reading = <Widget>[
          GroupedSection(
            title: '阅读',
            titlePadding: wide ? _firstSectionTitlePad : _sectionTitlePad,
            dividerIndent: 68,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('默认排版', style: context.text.bodyLarge),
                    const SizedBox(height: 14),
                    SegmentedControl<PdfViewLayoutMode>(
                      stacked: true,
                      segments: [for (final m in PdfViewLayoutMode.values) Segment(m, m.label, icon: m.icon)],
                      selected: prefs.layoutMode,
                      onChanged: (m) => _update((p) => p.copyWith(layoutMode: m)),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('默认页面滤镜', style: context.text.bodyLarge),
                    const SizedBox(height: 14),
                    SegmentedControl<ReadingColorMode>(
                      height: 40,
                      segments: [for (final m in ReadingColorMode.values) Segment(m, m.label, icon: m.icon)],
                      selected: prefs.readingColorMode,
                      onChanged: (m) => _update((p) => p.copyWith(readingColorMode: m)),
                    ),
                  ],
                ),
              ),
              _ScrollSpeedRow(
                value: prefs.mouseScrollSpeed,
                onChanged: (v) => _update((p) => p.copyWith(mouseScrollSpeed: v)),
              ),
              GroupRow(
                icon: Icons.vertical_align_center_rounded,
                title: '滚动时自动隐藏工具栏',
                subtitle: '手机上向下阅读时让出全部屏幕',
                padding: _rowPad,
                minHeight: 66,
                trailing: AppSwitch(value: prefs.autoHideHud, onChanged: (v) => _update((p) => p.copyWith(autoHideHud: v))),
              ),
            ],
          ),
          TranslationSettingsSection(controller: app.translation, titlePadding: _sectionTitlePad),
          GroupedSection(
            title: '批注与分享',
            titlePadding: _sectionTitlePad,
            dividerIndent: 68,
            footer: '批注以 PDF 标准批注写入文件（增量更新，原始内容完整保留，可随时还原）。Acrobat、Edge、WPS、手机阅读器和 AI 都能读到批注位置、引用原文与批注内容。',
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                child: Row(
                  children: [
                    const IconWell(icon: Icons.badge_outlined, size: 34),
                    const SizedBox(width: 16),
                    Text('作者名称', style: context.text.bodyLarge),
                    const SizedBox(width: 16),
                    Expanded(
                      child: TextField(
                        controller: _author,
                        textAlign: TextAlign.end,
                        decoration: const InputDecoration(hintText: 'Lumina', filled: false, border: InputBorder.none, enabledBorder: InputBorder.none),
                        onChanged: (v) {
                          _authorSave?.cancel();
                          _authorSave = Timer(const Duration(milliseconds: 500), () => _update((p) => p.copyWith(author: v)));
                        },
                      ),
                    ),
                  ],
                ),
              ),
              GroupRow(
                icon: Icons.save_alt_rounded,
                title: '自动写入 PDF',
                subtitle: '离开文档、切到后台或闲置时把批注写进文件',
                padding: _rowPad,
                minHeight: 66,
                trailing: AppSwitch(value: prefs.autoSaveToPdf, onChanged: (v) => _update((p) => p.copyWith(autoSaveToPdf: v))),
              ),
              GroupRow(
                icon: Icons.format_quote_rounded,
                title: 'Markdown 附带原句',
                subtitle: '导出时为每条批注附上它所在的完整句子',
                padding: _rowPad,
                minHeight: 66,
                trailing: AppSwitch(value: prefs.mdIncludeContext, onChanged: (v) => _update((p) => p.copyWith(mdIncludeContext: v))),
              ),
            ],
          ),
          GroupedSection(
            title: '关于',
            titlePadding: _sectionTitlePad,
            dividerIndent: 68,
            footer: 'Copyright (C) 2026 Gurara · 以 GNU GPL-3.0 协议开源。本程序按“原样”提供，不附带任何担保；你可以依据 GNU GPL-3.0 协议重新分发或修改，衍生作品须以相同协议开源。',
            children: [
              GroupRow(
                icon: Icons.info_outline_rounded,
                title: 'Lumina PDF',
                subtitle: '${_appVersion ?? '1.0.0'} · ${Platform.operatingSystem} · ${ui.ImageFilter.isShaderFilterSupported ? 'Impeller' : 'Skia'}',
                padding: _rowPad,
                minHeight: 66,
                showChevron: false,
              ),
              GroupRow(
                icon: Icons.code_rounded,
                title: 'GitHub 源码仓库',
                subtitle: 'Gurara-nya/Lumina-PDF · GNU GPL-3.0',
                padding: _rowPad,
                minHeight: 66,
                onTap: () => launchUrl(
                  Uri.parse('https://github.com/Gurara-nya/Lumina-PDF'),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              GroupRow(
                icon: Icons.description_outlined,
                title: '开源许可',
                padding: _rowPad,
                minHeight: 64,
                onTap: () => showLicensePage(context: context, applicationName: 'Lumina PDF', applicationVersion: _appVersion),
              ),
            ],
          ),
        ];

        return LargeTitleScrollView(
          maxContentWidth: 940,
          title: '设置',
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(margin, 8, margin, 148),
              sliver: SliverToBoxAdapter(
                child: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: appearance)),
                          const SizedBox(width: 28),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: reading)),
                        ],
                      )
                    : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...appearance, ...reading]),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ControlRow extends StatelessWidget {
  const _ControlRow({required this.icon, required this.title, required this.control});

  final IconData icon;
  final String title;
  final Widget control;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      child: Row(
        children: [
          IconWell(icon: icon, size: 34),
          const SizedBox(width: 16),
          Expanded(child: Text(title, style: context.text.bodyLarge)),
          const SizedBox(width: 12),
          control,
        ],
      ),
    );
  }
}

class _ScrollSpeedRow extends StatelessWidget {
  const _ScrollSpeedRow({required this.value, required this.onChanged});

  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final speed = value.clamp(AppPreferences.minMouseScrollSpeed, AppPreferences.maxMouseScrollSpeed);
    final isDefault = (speed - 1.0).abs() < 0.05;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const IconWell(icon: Icons.mouse_outlined, size: 34),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('鼠标滚轮速度', style: context.text.bodyLarge),
                    const SizedBox(height: 3),
                    Text('调整阅读 PDF 时滚轮的滚动幅度', style: context.text.bodySmall),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              ElasticPress(
                onTap: isDefault ? null : () => onChanged(1.0),
                enabled: !isDefault,
                pressedScale: 1.06,
                builder: (context, _) => Tooltip(
                  message: isDefault ? '默认速度' : '点击恢复默认 1.0×',
                  child: StatusChip(
                    label: '${speed.toStringAsFixed(1)}×',
                    tone: isDefault ? StatusTone.neutral : StatusTone.accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text('慢', style: context.text.labelSmall),
              Expanded(
                child: Slider(
                  value: speed,
                  min: AppPreferences.minMouseScrollSpeed,
                  max: AppPreferences.maxMouseScrollSpeed,
                  divisions: 47,
                  label: '${speed.toStringAsFixed(1)}×',
                  onChanged: (v) => onChanged(double.parse(v.toStringAsFixed(1))),
                ),
              ),
              Text('快', style: context.text.labelSmall),
            ],
          ),
        ],
      ),
    );
  }
}

/// The version this build was made from: pubspec's `version`, which the
/// Flutter tool compiles in (for example "1.0.0 (2)").
String? get _appVersion => appBuildName == null
    ? null
    : appBuildNumber == null
        ? appBuildName
        : '$appBuildName ($appBuildNumber)';
