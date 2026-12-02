import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Shows a short title at rest; an overflowing title pans between its ends.
/// Only the text repaints. The ticker stops during both reading pauses.
class ScrollingTitle extends StatelessWidget {
  const ScrollingTitle({super.key, required this.text, required this.style, this.enabled = true});
  final String text;
  final TextStyle style;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final measure = TextPainter(
          text: TextSpan(text: text, style: style),
          textDirection: direction,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final width = measure.width.ceilToDouble(), height = measure.height.ceilToDouble();
        measure.dispose();
        if (!constraints.hasBoundedWidth || width <= constraints.maxWidth) {
          return Text(text, style: style, softWrap: false, maxLines: 1);
        }
        final available = constraints.maxWidth;
        return SizedBox(
          width: available,
          height: height,
          child: _RollingText(
            text: text,
            style: style,
            scaler: scaler,
            direction: direction,
            travel: width - available,
            width: width,
            animate:
                enabled &&
                available > 2 &&
                TickerMode.valuesOf(context).enabled &&
                !MediaQuery.disableAnimationsOf(context),
          ),
        );
      },
    );
  }
}

class _RollingText extends StatefulWidget {
  const _RollingText({
    required this.text,
    required this.style,
    required this.scaler,
    required this.direction,
    required this.travel,
    required this.width,
    required this.animate,
  });
  final String text;
  final TextStyle style;
  final TextScaler scaler;
  final TextDirection direction;
  final double travel, width;
  final bool animate;
  @override
  State<_RollingText> createState() => _RollingTextState();
}

class _RollingTextState extends State<_RollingText> with SingleTickerProviderStateMixin {
  late final _position = AnimationController(vsync: this);
  Timer? _pause;

  @override
  void initState() {
    super.initState();
    _position.addStatusListener(_status);
    _reset();
  }

  void _reset() {
    _pause?.cancel();
    _position.stop();
    _position.value = 0;
    if (widget.animate) _rest(true);
  }

  void _rest(bool forward) {
    _pause?.cancel();
    _pause = Timer(Duration(milliseconds: forward ? 1450 : 1000), () {
      if (!mounted || !widget.animate) return;
      final ms = math.max(350, (1000 * widget.travel / 36).round());
      _position.animateTo(
        forward ? 1 : 0,
        duration: Duration(milliseconds: ms),
        curve: Curves.linear,
      );
    });
  }

  void _status(AnimationStatus status) {
    if (!widget.animate) return;
    if (status == AnimationStatus.completed || status == AnimationStatus.dismissed) _rest(_position.value < .5);
  }

  @override
  void didUpdateWidget(_RollingText old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text ||
        old.travel != widget.travel ||
        old.animate != widget.animate ||
        old.direction != widget.direction ||
        old.scaler != widget.scaler) {
      _reset();
    }
  }

  @override
  void dispose() {
    _pause?.cancel();
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Text(widget.text, style: widget.style, softWrap: false, maxLines: 1);
    return RepaintBoundary(
      child: ClipRect(
        child: OverflowBox(
          alignment: widget.direction == TextDirection.ltr ? Alignment.centerLeft : Alignment.centerRight,
          minWidth: widget.width,
          maxWidth: widget.width,
          child: AnimatedBuilder(
            animation: _position,
            child: text,
            builder: (context, child) => Transform.translate(
              offset: Offset((widget.direction == TextDirection.ltr ? -1 : 1) * widget.travel * _position.value, 0),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
