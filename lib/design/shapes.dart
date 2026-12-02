import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'colors.dart';
import 'controls.dart';
import 'motion.dart';

/// Polar "blob" shapes from the Material 3 Expressive shape library
/// (cookie, clover, flower …), defined as r(θ) = 1 − a + a·cos(nθ).
class BlobSpec {
  const BlobSpec(this.lobes, this.amplitude);

  final int lobes;
  final double amplitude;

  static const cookie9 = BlobSpec(9, 0.075);
  static const cookie12 = BlobSpec(12, 0.05);
  static const clover4 = BlobSpec(4, 0.15);
  static const flower6 = BlobSpec(6, 0.11);
  static const pill = BlobSpec(2, 0.12);

  double radiusAt(double theta) => 1 - amplitude + amplitude * math.cos(lobes * theta);
}

Path blobPath(Size size, BlobSpec a, {BlobSpec? b, double t = 0, double rotation = 0, int samples = 240}) {
  final c = size.center(Offset.zero);
  final r = size.shortestSide / 2;
  final path = Path();
  for (var i = 0; i <= samples; i++) {
    final theta = 2 * math.pi * i / samples;
    final ra = a.radiusAt(theta);
    final rr = b == null ? ra : ra + (b.radiusAt(theta) - ra) * t;
    final p = c + Offset(math.cos(theta + rotation), math.sin(theta + rotation)) * (r * rr);
    if (i == 0) {
      path.moveTo(p.dx, p.dy);
    } else {
      path.lineTo(p.dx, p.dy);
    }
  }
  return path..close();
}

class _BlobPainter extends CustomPainter {
  _BlobPainter({required this.spec, required this.color, this.rotation = 0, this.next, this.t = 0});

  final BlobSpec spec;
  final BlobSpec? next;
  final double t;
  final Color color;
  final double rotation;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(blobPath(size, spec, b: next, t: t, rotation: rotation), Paint()..color = color..isAntiAlias = true);
  }

  @override
  bool shouldRepaint(_BlobPainter old) =>
      old.spec != spec || old.next != next || old.t != t || old.color != color || old.rotation != rotation;
}

/// The expressive "cookie" action (FlClash's start button): a scalloped
/// accent shape that swells when pressed. With [spinning] it turns a little
/// when it appears, keeps turning slowly while hovered and spins a quarter
/// turn when tapped — then rests, so an idle screen costs nothing.
class CookieButton extends StatefulWidget {
  const CookieButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.size = 76,
    this.spinning = true,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final double size;
  final bool spinning;
  final String? tooltip;

  @override
  State<CookieButton> createState() => _CookieButtonState();
}

class _CookieButtonState extends State<CookieButton> with SingleTickerProviderStateMixin {
  /// Rotation in turns.
  late final AnimationController _spin = AnimationController.unbounded(vsync: this);

  @override
  void initState() {
    super.initState();
    if (widget.spinning) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _turn(0.18, const Duration(milliseconds: 1800), Curves.easeOutCubic));
    }
  }

  void _turn(double turns, Duration duration, Curve curve) {
    if (!mounted || !widget.spinning || Motion.reduced(context)) return;
    _spin.animateTo(_spin.value + turns, duration: duration, curve: curve);
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final reduce = Motion.reduced(context);
    Widget button = ElasticPress(
      onTap: widget.onPressed == null
          ? null
          : () {
              _turn(0.25, const Duration(milliseconds: 900), Curves.easeOutBack);
              widget.onPressed!();
            },
      pressedScale: 1.1,
      builder: (context, press) => SizedBox(
        width: widget.size,
        height: widget.size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _spin,
                builder: (context, _) => CustomPaint(
                  painter: _BlobPainter(
                    spec: BlobSpec.cookie9,
                    next: BlobSpec.cookie12,
                    t: press.clamp(0.0, 1.0),
                    color: scheme.primary,
                    rotation: reduce ? 0 : _spin.value * 2 * math.pi,
                  ),
                ),
              ),
            ),
            Icon(widget.icon, color: scheme.onPrimary, size: widget.size * 0.38),
          ],
        ),
      ),
    );
    button = MouseRegion(
      onEnter: (_) => _turn(1, const Duration(seconds: 18), Curves.linear),
      onExit: (_) => _turn(0.02, const Duration(milliseconds: 700), Curves.easeOutCubic),
      child: button,
    );
    if (widget.tooltip != null) button = Tooltip(message: widget.tooltip!, child: button);
    return Semantics(button: true, label: widget.tooltip, child: button);
  }
}

/// Material 3 Expressive wavy linear progress: a travelling sine wave for the
/// done part, a gap, then the flat track ending in a stop dot.
class WavyProgress extends StatefulWidget {
  const WavyProgress({
    super.key,
    required this.value,
    this.height = 12,
    this.animate = true,
    this.color,
    this.trackColor,
  });

  final double value;
  final double height;
  final bool animate;
  final Color? color;
  final Color? trackColor;

  @override
  State<WavyProgress> createState() => _WavyProgressState();
}

class _WavyProgressState extends State<WavyProgress> with SingleTickerProviderStateMixin {
  static const _cycle = Duration(milliseconds: 1600);
  late final AnimationController _phase = AnimationController(vsync: this, duration: _cycle);
  Timer? _rest;

  @override
  void initState() {
    super.initState();
    _wake();
  }

  /// The wave travels for a few cycles (on appearing, or when the progress
  /// changes) and then finishes its cycle and rests.
  void _wake() {
    if (!widget.animate) return;
    if (!_phase.isAnimating) _phase.repeat();
    _rest?.cancel();
    _rest = Timer(const Duration(milliseconds: 3200), () {
      if (!mounted) return;
      final remaining = ((1 - _phase.value) * _cycle.inMilliseconds).round();
      _phase.animateTo(1, duration: Duration(milliseconds: remaining));
    });
  }

  @override
  void didUpdateWidget(covariant WavyProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.animate) {
      _rest?.cancel();
      if (_phase.isAnimating) _phase.stop();
    } else if (!oldWidget.animate || oldWidget.value != widget.value) {
      _wake();
    }
  }

  @override
  void dispose() {
    _rest?.cancel();
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = Motion.reduced(context);
    return SpringBuilder(
      value: widget.value.clamp(0.0, 1.0),
      spring: Motion.surface,
      builder: (context, v, _) => AnimatedBuilder(
        animation: _phase,
        builder: (context, _) => CustomPaint(
          size: Size(double.infinity, widget.height),
          painter: _WavyPainter(
            value: v.clamp(0.0, 1.0),
            phase: reduce ? 0 : _phase.value,
            color: widget.color ?? context.scheme.primary,
            track: widget.trackColor ?? context.colors.inset,
          ),
        ),
      ),
    );
  }
}

class _WavyPainter extends CustomPainter {
  _WavyPainter({required this.value, required this.phase, required this.color, required this.track});

  final double value;
  final double phase;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    const stroke = 4.0;
    const amp = 2.6;
    const wavelength = 26.0;
    const gap = 5.0;
    final w = size.width;
    final end = (w * value).clamp(0.0, w);
    final activePaint = Paint()
      ..color = color
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    if (end > stroke) {
      final path = Path();
      // Wave amplitude eases in over the first wavelength so the start is flat.
      for (var x = stroke / 2; x <= end - stroke / 2; x += 1.5) {
        final ramp = (x / wavelength).clamp(0.0, 1.0);
        final y = cy + math.sin((x / wavelength - phase) * 2 * math.pi) * amp * ramp;
        if (x <= stroke / 2 + 0.01) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(path, activePaint);
    }
    final trackStart = end + gap + stroke / 2;
    if (trackStart < w - stroke / 2) {
      canvas.drawLine(
        Offset(trackStart, cy),
        Offset(w - stroke / 2, cy),
        Paint()
          ..color = track
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round,
      );
    }
    // Stop indicator.
    if (value < 0.995) {
      canvas.drawCircle(Offset(w - stroke / 2, cy), stroke / 2, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_WavyPainter old) =>
      old.value != value || old.phase != phase || old.color != color || old.track != track;
}

/// Material 3 Expressive loading indicator: an accent blob that morphs
/// between shapes while it spins.
class MorphLoader extends StatefulWidget {
  const MorphLoader({super.key, this.size = 44, this.color, this.contained = false});

  final double size;
  final Color? color;

  /// Draws the indicator on a tonal disc.
  final bool contained;

  @override
  State<MorphLoader> createState() => _MorphLoaderState();
}

class _MorphLoaderState extends State<MorphLoader> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 4200))
    ..repeat();
  static const _shapes = [BlobSpec.cookie9, BlobSpec.pill, BlobSpec.flower6, BlobSpec.clover4, BlobSpec.cookie12];

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.scheme.primary;
    final loader = AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final f = _c.value * _shapes.length;
        final i = f.floor() % _shapes.length;
        final local = f - f.floor();
        final t = Motion.emphasized.transform((local * 1.6).clamp(0.0, 1.0));
        return CustomPaint(
          size: Size.square(widget.contained ? widget.size * 0.62 : widget.size),
          painter: _BlobPainter(
            spec: _shapes[i],
            next: _shapes[(i + 1) % _shapes.length],
            t: t,
            color: color,
            rotation: _c.value * 2 * math.pi * 2.2,
          ),
        );
      },
    );
    if (!widget.contained) return SizedBox.square(dimension: widget.size, child: loader);
    return Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(color: context.scheme.primaryContainer, shape: BoxShape.circle),
      alignment: Alignment.center,
      child: loader,
    );
  }
}

/// A small sparkline (reading activity) with a soft gradient fill.
class Sparkline extends StatelessWidget {
  const Sparkline({super.key, required this.values, this.height = 44, this.color});

  final List<double> values;
  final double height;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: CustomPaint(
        size: Size.infinite,
        painter: _SparkPainter(values: values, color: color ?? context.scheme.primary),
      ),
    );
  }
}

class _SparkPainter extends CustomPainter {
  _SparkPainter({required this.values, required this.color});

  final List<double> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final maxV = values.reduce(math.max);
    final top = maxV <= 0 ? 1.0 : maxV;
    final pts = <Offset>[
      for (var i = 0; i < values.length; i++)
        Offset(size.width * i / (values.length - 1), size.height - 3 - (values[i] / top) * (size.height - 8)),
    ];
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 0; i < pts.length - 1; i++) {
      final a = pts[i], b = pts[i + 1];
      final mx = (a.dx + b.dx) / 2;
      path.cubicTo(mx, a.dy, mx, b.dy, b.dx, b.dy);
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.28), color.withValues(alpha: 0.0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 2.2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) => old.values != values || old.color != color;
}
