import 'package:material_ui/material_ui.dart';

import '../../design/colors.dart';
import '../../design/controls.dart';
import '../../design/glass.dart';
import '../../design/motion.dart';
import '../../design/navigation.dart';
import '../../design/shortcuts.dart';
import '../../design/tokens.dart';
import '../../models/annotation.dart';
import '../../state/reader_controller.dart';
import 'tool_glyph.dart';

/// The reader's floating glass tool dock with its contextual style tray.
class ToolDock extends StatelessWidget {
  const ToolDock({super.key, required this.controller, required this.compact, required this.onClearPage});

  final ReaderController controller;
  final bool compact;
  final VoidCallback onClearPage;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final tool = controller.activeTool;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSwitcher(
              duration: Motion.medium,
              reverseDuration: Motion.short,
              switchInCurve: Motion.spatialCurve,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: ScaleTransition(
                  scale: Tween(begin: 0.86, end: 1.0).animate(anim),
                  alignment: Alignment.bottomCenter,
                  child: child,
                ),
              ),
              child: tool.isBrowse
                  ? const SizedBox(key: ValueKey('none'), height: 0)
                  : Padding(
                      key: ValueKey(tool.group),
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _StyleTray(controller: controller, compact: compact, onClearPage: onClearPage),
                    ),
            ),
            if (compact)
              LayoutBuilder(
                builder: (context, limits) {
                  final tools = _ToolCapsule(controller: controller, compact: true);
                  if (limits.maxWidth >= 44.0 * ToolGroup.values.length + 10) return tools;
                  return SingleChildScrollView(scrollDirection: Axis.horizontal, child: tools);
                },
              )
            else
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ToolCapsule(controller: controller, compact: compact),
                  const SizedBox(width: 10),
                  GlassButtonGroup(
                    size: 46,
                    items: [
                      GlassGroupItem(
                        icon: Icons.undo_rounded,
                        tooltip: '撤销 (${AppShortcuts.label(context, 'Z')})',
                        onPressed: controller.canUndo ? controller.undo : null,
                      ),
                      GlassGroupItem(
                        icon: Icons.redo_rounded,
                        tooltip: '重做 (${AppShortcuts.isApple(context) ? '⇧⌘Z' : 'Ctrl+Y'})',
                        onPressed: controller.canRedo ? controller.redo : null,
                      ),
                    ],
                  ),
                ],
              ),
          ],
        );
      },
    );
  }
}

class _ToolCapsule extends StatelessWidget {
  const _ToolCapsule({required this.controller, required this.compact});

  final ReaderController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final groups = ToolGroup.values;
    final item = compact ? 44.0 : 46.0;
    const pad = 5.0;
    final scheme = context.scheme;
    final c = controller;
    final h = item + pad * 2;
    return SizedBox(
      height: h,
      width: item * groups.length + pad * 2,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: LiquidGlass(borderRadius: h / 2, shadow: GlassShadow.dock, child: const SizedBox.expand()),
          ),
          LiquidSelector(
            count: groups.length,
            selectedIndex: groups.indexOf(c.activeTool.group),
            onSelected: (i) => c.selectGroup(groups[i]),
            height: h,
            padding: pad,
            lensGrowth: 6,
            platterColor: scheme.primary.withValues(alpha: context.colors.isDark ? 0.26 : 0.14),
            itemBuilder: (context, i, emphasis, magnify) => _ToolButton(
              group: groups[i],
              size: item,
              emphasis: emphasis,
              magnify: magnify,
              dotColor: _dotColorFor(groups[i]),
            ),
          ),
        ],
      ),
    );
  }

  Color? _dotColorFor(ToolGroup g) {
    if (controller.activeTool.group != g) return null;
    return switch (g) {
      ToolGroup.browse || ToolGroup.eraser => null,
      _ => controller.activeColor,
    };
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({required this.group, required this.size, required this.emphasis, required this.magnify, this.dotColor});

  final ToolGroup group;
  final double size;
  final double emphasis;
  final double magnify;
  final Color? dotColor;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final color = Color.lerp(scheme.onSurface, scheme.primary, emphasis)!;
    return Tooltip(
      message: group.label,
      child: Semantics(
        button: true,
        selected: emphasis > 0.5,
        label: group.label,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Transform.scale(
            scale: magnify,
            child: Stack(
              alignment: Alignment.center,
              children: [
                ToolGlyph(group: group, emphasis: emphasis, color: color),
                if (dotColor != null)
                  Positioned(
                    bottom: 6,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white.withValues(alpha: 0.9), width: 0.8),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StyleTray extends StatelessWidget {
  const _StyleTray({required this.controller, required this.compact, required this.onClearPage});

  final ReaderController controller;
  final bool compact;
  final VoidCallback onClearPage;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final tool = c.activeTool;
    final children = <Widget>[];
    void gap([double w = 12]) => children.add(SizedBox(width: w));

    switch (tool.group) {
      case ToolGroup.markup:
        children.add(SizedBox(
          width: compact ? 132 : 228,
          child: SegmentedControl<AnnotationTool>(
            iconsOnly: compact,
            height: 34,
            segments: const [
              Segment(AnnotationTool.highlight, '高亮', icon: Icons.border_color_rounded),
              Segment(AnnotationTool.underline, '下划线', icon: Icons.format_underlined_rounded),
              Segment(AnnotationTool.strikethrough, '删除线', icon: Icons.strikethrough_s_rounded),
            ],
            selected: tool,
            onChanged: c.selectTool,
          ),
        ));
        gap();
        children.add(_Swatches(controller: c));
        if (tool == AnnotationTool.highlight) {
          gap();
          children.add(_LabeledSlider(icon: Icons.opacity_rounded, value: c.opacity, min: 0.15, max: 0.72, label: '${(c.opacity * 100).round()}%', onChanged: c.setOpacity));
        }
      case ToolGroup.ink:
        children.add(SizedBox(
          width: compact ? 92 : 168,
          child: SegmentedControl<AnnotationTool>(
            iconsOnly: compact,
            height: 34,
            segments: const [
              Segment(AnnotationTool.pen, '钢笔', icon: Icons.draw_rounded),
              Segment(AnnotationTool.marker, '荧光笔', icon: Icons.brush_rounded),
            ],
            selected: tool,
            onChanged: c.selectTool,
          ),
        ));
        gap();
        children.add(_Swatches(controller: c));
        gap();
        final marker = tool == AnnotationTool.marker;
        children.add(_LabeledSlider(
          icon: Icons.line_weight_rounded,
          value: c.strokeWidth.clamp(marker ? 6.0 : 0.8, marker ? 30.0 : 12.0),
          min: marker ? 6 : 0.8,
          max: marker ? 30 : 12,
          label: c.strokeWidth.toStringAsFixed(1),
          onChanged: c.setStrokeWidth,
        ));
        gap();
        children.add(_ChipToggle(
          icon: Icons.edit_off_rounded,
          label: '仅触控笔',
          value: c.stylusOnly,
          onChanged: c.setStylusOnly,
          tooltip: '开启后手指只用于滚动和缩放（防误触）',
        ));
      case ToolGroup.shape:
        children.add(SizedBox(
          width: 5 * 38.0,
          child: SegmentedControl<AnnotationShapeKind>(
            iconsOnly: true,
            height: 34,
            segments: [for (final k in AnnotationShapeKind.values) Segment(k, k.label, icon: k.icon)],
            selected: c.shapeKind,
            onChanged: c.setShapeKind,
          ),
        ));
        if (!c.shapeKind.isLinear) {
          gap(8);
          children.add(_ChipToggle(icon: Icons.format_color_fill_rounded, label: '填充', value: c.shapeFilled, onChanged: c.setShapeFilled));
        }
        gap();
        children.add(_Swatches(controller: c));
        gap();
        children.add(_LabeledSlider(icon: Icons.line_weight_rounded, value: c.strokeWidth.clamp(0.8, 12.0), min: 0.8, max: 12, label: c.strokeWidth.toStringAsFixed(1), onChanged: c.setStrokeWidth));
      case ToolGroup.note:
        children.add(_Hint(icon: Icons.touch_app_rounded, text: '点按页面放置便签'));
        gap();
        children.add(_Swatches(controller: c));
      case ToolGroup.text:
        children.add(_Hint(icon: Icons.touch_app_rounded, text: '点按页面输入文字'));
        gap();
        children.add(_Swatches(controller: c));
        gap();
        children.add(_LabeledSlider(icon: Icons.format_size_rounded, value: c.textFontSize, min: 9, max: 40, label: '${c.textFontSize.round()}', onChanged: c.setTextFontSize));
      case ToolGroup.eraser:
        children.add(_Hint(icon: Icons.gesture_rounded, text: '点按或划过批注即可擦除'));
        if (c.annotationCountForPage(c.currentPage) > 0) {
          gap();
          children.add(PillButton(label: '清空本页', icon: Icons.delete_sweep_outlined, compact: true, style: PillStyle.tonal, onPressed: onClearPage));
        }
      case ToolGroup.browse:
        break;
    }
    if (compact) {
      gap(8);
      children.add(_UndoRedo(controller: c));
    }

    final maxW = MediaQuery.sizeOf(context).width - 20;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxW),
      child: LiquidGlass(
        borderRadius: 26,
        shadow: GlassShadow.dock,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }
}

class _UndoRedo extends StatelessWidget {
  const _UndoRedo({required this.controller});

  final ReaderController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    Widget b(IconData icon, VoidCallback? onTap, String tip) => Tooltip(
      message: tip,
      child: ElasticPress(
        onTap: onTap,
        enabled: onTap != null,
        builder: (context, _) => SizedBox(
          width: 36,
          height: 36,
          child: Icon(icon, size: 21, color: onTap == null ? scheme.onSurface.withValues(alpha: 0.3) : scheme.onSurface),
        ),
      ),
    );
    return Row(mainAxisSize: MainAxisSize.min, children: [
      b(Icons.undo_rounded, controller.canUndo ? controller.undo : null, '撤销'),
      b(Icons.redo_rounded, controller.canRedo ? controller.redo : null, '重做'),
    ]);
  }
}

class _Swatches extends StatelessWidget {
  const _Swatches({required this.controller});

  final ReaderController controller;

  @override
  Widget build(BuildContext context) {
    final current = controller.activeColor.toARGB32();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < AnnotationColors.swatches.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2.5),
            child: ColorDot(
              color: AnnotationColors.swatches[i],
              selected: AnnotationColors.swatches[i].toARGB32() == current,
              size: 27,
              tooltip: AnnotationColors.names[i],
              onTap: () => controller.setActiveColor(AnnotationColors.swatches[i]),
            ),
          ),
      ],
    );
  }
}

class _LabeledSlider extends StatelessWidget {
  const _LabeledSlider({
    required this.icon,
    required this.value,
    required this.min,
    required this.max,
    required this.label,
    required this.onChanged,
  });

  final IconData icon;
  final double value;
  final double min;
  final double max;
  final String label;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 17, color: context.scheme.onSurfaceVariant),
        SizedBox(
          width: 112,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(trackHeight: 4, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9)),
            child: Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged),
          ),
        ),
        SizedBox(
          width: 34,
          child: Text(label, style: context.text.labelMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        ),
      ],
    );
  }
}

class _ChipToggle extends StatelessWidget {
  const _ChipToggle({required this.icon, required this.label, required this.value, required this.onChanged, this.tooltip});

  final IconData icon;
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final fg = value ? scheme.onPrimary : scheme.onSurface;
    Widget chip = ElasticPress(
      onTap: () => onChanged(!value),
      pressedScale: 1.06,
      builder: (context, _) => AnimatedContainer(
        duration: Motion.short,
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: ShapeDecoration(
          color: value ? scheme.primary : scheme.onSurface.withValues(alpha: 0.07),
          shape: const StadiumBorder(),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 6),
            Text(label, style: context.text.labelMedium?.copyWith(color: fg, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
    if (tooltip != null) chip = Tooltip(message: tooltip!, child: chip);
    return chip;
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: context.scheme.primary),
        const SizedBox(width: 6),
        Text(text, style: context.text.labelLarge),
      ],
    );
  }
}

/// Keeps a bit of [Insets] referenced for layout parity with the shell.
const double kToolDockClearance = Insets.dockHeight + 40;
