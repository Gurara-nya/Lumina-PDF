import 'package:material_ui/material_ui.dart';

import '../design/colors.dart';
import '../design/controls.dart';
import '../design/glass.dart';
import '../design/motion.dart';
import '../design/tokens.dart';

/// A page with an iOS-style large title that hands over to a compact glass
/// capsule as the content scrolls beneath it.
class LargeTitleScrollView extends StatefulWidget {
  const LargeTitleScrollView({
    super.key,
    required this.title,
    required this.slivers,
    this.subtitle,
    this.actions = const [],
    this.maxContentWidth = 1360,
    this.cacheExtent,
  });

  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final List<Widget> slivers;

  /// Width of the centred content column on wide windows.
  final double maxContentWidth;
  final double? cacheExtent;

  @override
  State<LargeTitleScrollView> createState() => _LargeTitleScrollViewState();
}

class _LargeTitleScrollViewState extends State<LargeTitleScrollView> {
  final _scroll = ScrollController();
  final ValueNotifier<double> _collapse = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      final v = ((_scroll.offset - 36) / 36).clamp(0.0, 1.0);
      if ((v - _collapse.value).abs() > 0.01 || v == 0 || v == 1) _collapse.value = v;
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _collapse.dispose();
    super.dispose();
  }

  void _scrollToTop() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      0,
      duration: Motion.reduced(context) ? Duration.zero : const Duration(milliseconds: 360),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.paddingOf(context);
    final margin = Insets.page(context, maxContent: widget.maxContentWidth);
    final compact = context.isCompact;
    final barHeight = context.isDesktop ? 40.0 : 44.0;
    final titleStyle = (compact ? context.text.displayMedium : context.text.headlineLarge)?.copyWith(fontWeight: FontWeight.w800);
    final compactActions = widget.actions.where((a) => a is! SizedBox).toList();
    return Stack(
      children: [
        Positioned.fill(
          child: CustomScrollView(
            controller: _scroll,
            scrollCacheExtent: widget.cacheExtent == null ? null : ScrollCacheExtent.pixels(widget.cacheExtent!),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(margin, pad.top + (compact ? 14 : 26), margin, 14),
                sliver: SliverToBoxAdapter(
                  child: ValueListenableBuilder<double>(
                    valueListenable: _collapse,
                    builder: (context, c, child) => Opacity(opacity: (1 - c * 1.4).clamp(0.0, 1.0), child: child),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(widget.title, style: titleStyle),
                              if (widget.subtitle != null) ...[
                                const SizedBox(height: 2),
                                Text(widget.subtitle!, style: context.text.bodyMedium?.copyWith(color: context.scheme.onSurfaceVariant)),
                              ],
                            ],
                          ),
                        ),
                        for (final a in widget.actions) ...[const SizedBox(width: 10), a],
                      ],
                    ),
                  ),
                ),
              ),
              ...widget.slivers,
            ],
          ),
        ),
        // Compact left title capsule + floating right actions that take over as content scrolls.
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: RepaintBoundary(
            child: ValueListenableBuilder<double>(
            valueListenable: _collapse,
            builder: (context, c, child) => IgnorePointer(
              ignoring: c < 0.5,
              child: Opacity(
                opacity: c,
                child: Transform.translate(offset: Offset(0, -8 * (1 - c)), child: child),
              ),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(margin, pad.top + 10, margin, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  ElasticPress(
                    onTap: _scrollToTop,
                    pressedScale: 1.06,
                    builder: (context, press) => LiquidGlass(
                      key: const ValueKey('collapsed-title-capsule'),
                      borderRadius: barHeight / 2,
                      variant: GlassVariant.regular,
                      shadow: GlassShadow.button,
                      brightness: 1 + 0.14 * press.clamp(0.0, 1.2),
                      child: SizedBox(
                        height: barHeight,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: Center(
                            widthFactor: 1,
                            child: Text(
                              widget.title,
                              style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                              maxLines: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const Spacer(),
                  for (final a in compactActions) ...[
                    const SizedBox(width: 8),
                    SizedBox(height: barHeight, child: Center(child: a)),
                  ],
                ],
              ),
            ),
          ),
          ),
        ),
      ],
    );
  }
}

/// Glass action button used in page headers.
class GlassActionButton extends StatelessWidget {
  const GlassActionButton({super.key, required this.icon, required this.onPressed, this.label, this.tooltip, this.prominent = false});

  final IconData icon;
  final String? label;
  final String? tooltip;
  final bool prominent;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return GlassButton(
      icon: icon,
      label: label,
      tooltip: tooltip,
      prominent: prominent,
      size: context.isDesktop ? 40 : 44,
      onPressed: onPressed,
    );
  }
}
