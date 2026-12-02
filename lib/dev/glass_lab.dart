// Developer harness for validating the Liquid Glass shader on real hardware.
//
// flutter run -d windows --enable-impeller -t lib/dev/glass_lab.dart
// (add --dart-define=LG_DEBUG=1 to visualise the shader coordinate space)
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../design/glass.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassEngine.warmUp();
  runApp(const _GlassLabApp());
}

class _GlassLabApp extends StatelessWidget {
  const _GlassLabApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2563EB)),
      builder: (context, child) => GlassCaptureHost(child: child!),
      home: const _GlassLab(),
    );
  }
}

class _GlassLab extends StatelessWidget {
  const _GlassLab();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Stack(
        children: [
          const Positioned.fill(child: CustomPaint(painter: _Checker())),
          if (const bool.fromEnvironment('LAB_SPLIT'))
            const Positioned.fill(
              child: Column(
                children: [
                  Expanded(child: ColoredBox(color: Color(0xFFFF0000), child: SizedBox.expand())),
                  Expanded(child: ColoredBox(color: Color(0xFF0000FF), child: SizedBox.expand())),
                ],
              ),
            ),
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.all(40),
              child: Text(
                'Liquid Glass ${LiquidGlassEngine.refractionAvailable ? "REFRACTION ON" : "fallback"} '
                '— The quick brown fox jumps over the lazy dog. 液态玻璃折射测试 ' * 12,
                style: const TextStyle(fontSize: 22, height: 1.5, fontWeight: FontWeight.w700),
              ),
            ),
          ),
          Positioned(
            left: 60,
            top: 60,
            width: 420,
            height: 72,
            child: LiquidGlass(
              borderRadius: 36,
              child: Center(
                child: Text('Top-left capsule', style: TextStyle(color: scheme.onSurface)),
              ),
            ),
          ),
          Positioned(
            left: 560,
            top: 220,
            width: 220,
            height: 220,
            child: const LiquidGlass(
              borderRadius: 110,
              variant: GlassVariant.clear,
              child: SizedBox.expand(),
            ),
          ),
          Positioned(
            left: 120,
            top: 300,
            width: 360,
            height: 240,
            child: Transform.rotate(
              angle: 0.0,
              child: Transform.scale(
                scale: 0.8,
                child: const LiquidGlass(
                  borderRadius: 40,
                  variant: GlassVariant.thick,
                  child: Center(child: Text('scaled 0.8')),
                ),
              ),
            ),
          ),
          Positioned(
            right: 40,
            top: 40,
            bottom: 40,
            width: 260,
            child: ListView.builder(
              itemCount: 30,
              itemBuilder: (context, i) => Padding(
                padding: const EdgeInsets.all(8),
                child: SizedBox(
                  height: 70,
                  child: LiquidGlass(
                    borderRadius: 22,
                    child: Center(child: Text('Scrolled $i')),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 60,
            bottom: 50,
            width: 640,
            height: 64,
            child: LiquidGlass(
              borderRadius: 32,
              tint: scheme.primary,
              child: const Center(child: Text('Tinted dock')),
            ),
          ),
        ],
      ),
    );
  }
}

class _Checker extends CustomPainter {
  const _Checker();

  @override
  void paint(Canvas canvas, Size size) {
    const cell = 32.0;
    final colors = [const Color(0xFFFFD43B), const Color(0xFF38BDF8), const Color(0xFFFB7185), const Color(0xFF4ADE80)];
    for (var y = 0; y * cell < size.height; y++) {
      for (var x = 0; x * cell < size.width; x++) {
        final c = colors[(x + y * 3) % colors.length];
        canvas.drawRect(
          Rect.fromLTWH(x * cell, y * cell, cell, cell),
          Paint()..color = (x + y).isEven ? c : Colors.white,
        );
      }
    }
    final p = Paint()
      ..color = Colors.black
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;
    for (var i = 0; i < 40; i++) {
      final x = i * 60.0;
      canvas.drawLine(Offset(x, 0), Offset(x + math.sin(i.toDouble()) * 80, size.height), p);
    }
  }

  @override
  bool shouldRepaint(_Checker oldDelegate) => false;
}
