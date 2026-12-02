// Same-scene benchmark for the glass material, independent of reader layout.
import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../design/glass.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassEngine.warmUp();
  final surface = GlobalKey();
  final scene = GlobalKey<_SceneState>();
  final report = <String, Object>{};
  final dir = File(Platform.resolvedExecutable).parent;
  final timings = <ui.FrameTiming>[];
  WidgetsBinding.instance.addTimingsCallback(timings.addAll);
  try {
    runApp(
      MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: surface,
            child: _Scene(key: scene),
          ),
        ),
      ),
    );
    await WidgetsBinding.instance.endOfFrame;
    scene.currentState!.motion.repeat();
    await Future<void>.delayed(const Duration(seconds: 2));
    final start = developer.Timeline.now;
    await Future<void>.delayed(const Duration(seconds: 6));
    final end = developer.Timeline.now;
    scene.currentState!.motion
      ..stop()
      ..value = 0;
    await Future<void>.delayed(const Duration(milliseconds: 1250));
    final sample = timings.where((f) {
      final t = f.timestampInMicroseconds(ui.FramePhase.buildStart);
      return t >= start && t < end;
    }).toList();
    if (sample.isEmpty) throw StateError('No timed frames');
    double p90(Iterable<Duration> values) {
      final sorted = values.map((v) => v.inMicroseconds).toList()..sort();
      return sorted[((sorted.length - 1) * .9).round()] / 1000;
    }

    report['frames'] = sample.length;
    report['uiP90ms'] = p90(sample.map((f) => f.buildDuration));
    report['rasterP90ms'] = p90(sample.map((f) => f.rasterDuration));
    final frame = await (surface.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
    try {
      final rgba = (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      double luma(int x, int y) {
        final i = (y * frame.width + x) * 4;
        return .2126 * rgba.getUint8(i) + .7152 * rgba.getUint8(i + 1) + .0722 * rgba.getUint8(i + 2);
      }

      final bare = luma(308, 221) - luma(92, 221);
      report['regularContrastRetained'] = (luma(308, 163) - luma(92, 163)) / bare;
      report['refraction'] = LiquidGlassEngine.refractionAvailable;
    } finally {
      frame.dispose();
    }
    await File('${dir.path}/material-profile.json').writeAsString(jsonEncode(report), flush: true);
  } finally {
    WidgetsBinding.instance.removeTimingsCallback(timings.addAll);
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
  }
  exit(0);
}

class _Scene extends StatefulWidget {
  const _Scene({super.key});
  @override
  State<_Scene> createState() => _SceneState();
}

class _SceneState extends State<_Scene> with SingleTickerProviderStateMixin {
  late final motion = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600));
  @override
  void dispose() {
    motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = GlassThemeData.fromScheme(Theme.of(context).colorScheme, opaqueColor: Colors.white);
    return SizedBox(
      width: 400,
      height: 240,
      child: GlassTheme(
        data: theme,
        child: Stack(
          children: [
            const Positioned.fill(
              child: Row(
                children: [
                  Expanded(
                    child: ColoredBox(color: Color(0xff60666c), child: SizedBox.expand()),
                  ),
                  Expanded(
                    child: ColoredBox(color: Color(0xffd3d8dd), child: SizedBox.expand()),
                  ),
                ],
              ),
            ),
            for (var i = 0; i < 6; i++)
              Positioned(
                left: 15 + i * 64.0,
                top: 36,
                width: 49,
                height: 49,
                child: AnimatedBuilder(
                  animation: motion,
                  builder: (context, child) => LiquidGlass(
                    variant: GlassVariant.clear,
                    borderRadius: 24.5,
                    glowAt: Offset(24 + 12 * math.sin(2 * math.pi * motion.value), 18),
                    glow: motion.value,
                    child: child!,
                  ),
                  child: const Icon(Icons.more_horiz_rounded, size: 18),
                ),
              ),
            Positioned(
              left: 24,
              right: 24,
              top: 123,
              height: 73,
              child: AnimatedBuilder(
                animation: motion,
                builder: (context, child) => LiquidGlass(
                  borderRadius: 23,
                  glowAt: Offset(160 + 82 * math.sin(2 * math.pi * motion.value), 35),
                  glow: motion.value,
                  child: child!,
                ),
                child: const Center(child: Icon(Icons.format_underlined_rounded, size: 20)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
