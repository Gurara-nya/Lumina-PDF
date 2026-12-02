// Developer harness for the liquid controls: renders fused glass shapes and
// drives the real switch / tabs / dock / button rows with synthetic touches
// (no OS input involved), so pressed, dragged and melting states can be
// inspected in a screenshot.
//
// flutter run -d windows -t lib/dev/liquid_lab.dart
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../design/colors.dart';
import '../design/controls.dart';
import '../design/glass.dart';
import '../design/navigation.dart';
import '../design/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassEngine.warmUp();
  runApp(const _LabApp());
}

const _dark = bool.fromEnvironment('LAB_DARK');

class _LabApp extends StatelessWidget {
  const _LabApp();

  @override
  Widget build(BuildContext context) {
    final theme = buildLuminaTheme(
      brightness: _dark ? Brightness.dark : Brightness.light,
      seed: AccentPreset.values.first.color,
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      builder: (context, child) => GlassTheme(
        data: GlassThemeData.fromScheme(theme.colorScheme, opaqueColor: theme.colorScheme.surfaceContainerHigh),
        child: child!,
      ),
      home: const _Lab(),
    );
  }
}

class _Lab extends StatefulWidget {
  const _Lab();

  @override
  State<_Lab> createState() => _LabState();
}

class _LabState extends State<_Lab> {
  final _row = GlobalKey();
  final _group = GlobalKey();
  final _switchHeld = GlobalKey();
  final _segDrag = GlobalKey();
  final _dock = GlobalKey();
  final List<Timer> _timers = [];
  bool _s1 = false, _s2 = true, _s3 = true;
  int _seg = 0, _seg2 = 1, _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _timers.add(Timer(const Duration(milliseconds: 900), _drive));
    });
  }

  @override
  void dispose() {
    for (final t in _timers) {
      t.cancel();
    }
    super.dispose();
  }

  Rect _rect(GlobalKey key) {
    final box = key.currentContext!.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  void _send(PointerEvent e) => GestureBinding.instance.handlePointerEvent(e);

  /// Holds a finger down at [at] (pointer [id]).
  void _hold(int id, Offset at) =>
      _send(PointerDownEvent(pointer: id, position: at, kind: PointerDeviceKind.touch));

  /// Drags pointer [id] from [from] to [to] over [steps] frames, then keeps
  /// it swinging around [to] so the lens is caught mid-motion.
  void _drag(int id, Offset from, Offset to, {double swing = 0, int period = 900}) {
    _hold(id, from);
    var last = from;
    var k = 0;
    const steps = 14;
    _timers.add(Timer.periodic(const Duration(milliseconds: 16), (t) {
      k++;
      Offset next;
      if (k <= steps) {
        next = Offset.lerp(from, to, k / steps)!;
      } else if (swing > 0) {
        final phase = (k - steps) * 16 / period * 2 * math.pi;
        next = to + Offset(math.sin(phase) * swing, 0);
      } else {
        t.cancel();
        return;
      }
      _send(PointerMoveEvent(pointer: id, position: next, delta: next - last, kind: PointerDeviceKind.touch));
      last = next;
    }));
  }

  void _drive() {
    if (!mounted) return;
    // Middle button of the fused row: held.
    final row = _rect(_row);
    _hold(201, Offset(row.center.dx, row.center.dy));
    // First action of the capsule group: held.
    final group = _rect(_group);
    _hold(202, Offset(group.left + group.height / 2, group.center.dy));
    // Switch: held (lens up).
    final sw = _rect(_switchHeld);
    _hold(203, sw.center);
    // Tabs: lens dragged between options, swinging.
    final seg = _rect(_segDrag);
    final segW = seg.width / 3;
    _drag(204, Offset(seg.left + segW * 1.5, seg.center.dy), Offset(seg.left + segW * 2.1, seg.center.dy), swing: 34);
    // Dock: lens dragged, swinging fast.
    final dock = _rect(_dock);
    final itemW = dock.width / 3;
    _drag(205, Offset(dock.left + itemW * 0.5, dock.center.dy), Offset(dock.left + itemW * 1.4, dock.center.dy), swing: 60, period: 700);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = context.colors;
    final label = Theme.of(context).textTheme.labelLarge;
    return Scaffold(
      backgroundColor: colors.page,
      body: Stack(
        children: [
          const Positioned.fill(child: CustomPaint(painter: _Backdrop())),
          Positioned(
            left: 40,
            top: 30,
            child: Text(
              'Liquid lab — ${LiquidGlassEngine.refractionAvailable ? "refraction" : "fallback"}',
              style: label,
            ),
          ),
          // 1. Static goo: a row of drops melting as the middle one swells.
          for (final (i, p) in [0.0, 0.45, 1.0].indexed)
            Positioned(
              left: 40,
              top: 70 + i * 70.0,
              width: 200,
              height: 60,
              child: GooGlass(shape: _rowShape(p), variant: GlassVariant.clear),
            ),
          // 2. Menu droplet: plate growing out of a button.
          for (final (i, t) in [0.15, 0.4, 0.75].indexed)
            Positioned(
              left: 280 + i * 150.0,
              top: 60,
              width: 140,
              height: 220,
              child: GooGlass(shape: _dropletShape(t), variant: GlassVariant.thick, shadow: GlassShadow.menu),
            ),
          // 3. Real controls, driven by synthetic touches.
          Positioned(
            left: 760,
            top: 70,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Fused row (middle held)', style: label),
                const SizedBox(height: 10),
                GlassActionRow(
                  key: _row,
                  size: 44,
                  items: [
                    GlassGroupItem(icon: Icons.arrow_back_ios_new_rounded, onPressed: () {}),
                    GlassGroupItem(icon: Icons.view_sidebar_outlined, onPressed: () {}, badge: 3),
                    GlassGroupItem(icon: Icons.filter_none_rounded, onPressed: () {}),
                  ],
                ),
                const SizedBox(height: 26),
                Text('Capsule group (first held)', style: label),
                const SizedBox(height: 10),
                GlassButtonGroup(
                  key: _group,
                  size: 44,
                  items: [
                    GlassGroupItem(icon: Icons.search_rounded, onPressed: () {}),
                    GlassGroupItem(icon: Icons.bookmark_border_rounded, onPressed: () {}),
                  ],
                ),
                const SizedBox(height: 26),
                Text('Switches: off · on · held', style: label),
                const SizedBox(height: 12),
                Row(
                  children: [
                    AppSwitch(value: _s1, onChanged: (v) => setState(() => _s1 = v)),
                    const SizedBox(width: 22),
                    AppSwitch(value: _s2, onChanged: (v) => setState(() => _s2 = v)),
                    const SizedBox(width: 22),
                    AppSwitch(key: _switchHeld, value: _s3, onChanged: (v) => setState(() => _s3 = v)),
                  ],
                ),
              ],
            ),
          ),
          Positioned(
            left: 40,
            top: 330,
            width: 420,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Tabs at rest', style: label),
                const SizedBox(height: 10),
                SegmentedControl<int>(
                  selected: _seg,
                  onChanged: (v) => setState(() => _seg = v),
                  segments: const [Segment(0, '全部'), Segment(1, '已批注'), Segment(2, '已读完')],
                ),
                const SizedBox(height: 26),
                Text('Tabs: lens dragged', style: label),
                const SizedBox(height: 10),
                SegmentedControl<int>(
                  key: _segDrag,
                  selected: _seg2,
                  onChanged: (v) => setState(() => _seg2 = v),
                  segments: const [
                    Segment(0, '连续', icon: Icons.view_day_outlined),
                    Segment(1, '单页', icon: Icons.crop_portrait_rounded),
                    Segment(2, '双页', icon: Icons.menu_book_outlined),
                  ],
                ),
              ],
            ),
          ),
          Positioned(
            left: 520,
            top: 330,
            child: Container(
              width: 220,
              height: 130,
              decoration: ShapeDecoration(color: scheme.primaryContainer, shape: const StadiumBorder()),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 30,
            child: Center(
              child: SizedBox(
                key: _dock,
                width: 86.0 * 3 + 8,
                height: 62,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    const Positioned.fill(
                      child: LiquidGlass(borderRadius: 31, shadow: GlassShadow.dock, grouped: false, child: SizedBox.expand()),
                    ),
                    LiquidSelector(
                      count: 3,
                      selectedIndex: _tab,
                      onSelected: (i) => setState(() => _tab = i),
                      height: 62,
                      itemBuilder: (context, i, e, m) => Transform.scale(
                        scale: m,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              [Icons.auto_stories_rounded, Icons.edit_note_rounded, Icons.settings_rounded][i],
                              color: Color.lerp(scheme.onSurface, scheme.primary, e),
                            ),
                            Text(['书架', '批注', '设置'][i], style: TextStyle(fontSize: 10.5, color: Color.lerp(scheme.onSurface, scheme.primary, e))),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static GooShape _rowShape(double p) {
    const s = 44.0, gap = 8.0;
    final pills = <GlassPill>[];
    for (var i = 0; i < 3; i++) {
      final g = i == 1 ? 4.0 * p : 0.0;
      pills.add(GlassPill(Rect.fromLTWH(10 + i * (s + gap), 8, s, s).inflate(g), s / 2 + g));
    }
    return GooShape(pills, blends: [0, 17 * p, 17 * p]);
  }

  static GooShape _dropletShape(double t) {
    final button = Rect.fromCircle(center: const Offset(70, 30), radius: 22);
    final droplet = Rect.fromCircle(center: button.center, radius: 9);
    final target = const Rect.fromLTWH(8, 64, 124, 148);
    final rect = Rect.lerp(droplet, target, t)!;
    final melt = 1 - t;
    final stem = Rect.fromCircle(center: droplet.center, radius: 9 * (0.35 + 0.65 * melt));
    return GooShape(
      [GlassPill(rect, math.min(rect.shortestSide / 2, 22 + 60 * melt)), GlassPill.capsule(stem)],
      blends: [0, 30 * melt],
    );
  }
}

class _Backdrop extends CustomPainter {
  const _Backdrop();

  @override
  void paint(Canvas canvas, Size size) {
    const colors = [Color(0xFFFFC857), Color(0xFF4CC9F0), Color(0xFFF72585), Color(0xFF80ED99), Color(0xFF7209B7)];
    const band = 46.0;
    for (var i = 0; i * band < size.width + size.height; i++) {
      final p = Paint()..color = colors[i % colors.length].withValues(alpha: _dark ? 0.55 : 0.75);
      final path = Path()
        ..moveTo(i * band, 0)
        ..lineTo(i * band + band * 0.5, 0)
        ..lineTo(i * band + band * 0.5 - size.height, size.height)
        ..lineTo(i * band - size.height, size.height)
        ..close();
      canvas.drawPath(path, p);
    }
    final tp = TextPainter(
      text: TextSpan(
        text: 'Lumina 液态玻璃 · The quick brown fox jumps over the lazy dog. ' * 40,
        style: TextStyle(fontSize: 19, height: 1.6, fontWeight: FontWeight.w700, color: _dark ? Colors.white70 : Colors.black87),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width - 60);
    tp.paint(canvas, const Offset(30, 300));
  }

  @override
  bool shouldRepaint(_Backdrop oldDelegate) => false;
}
