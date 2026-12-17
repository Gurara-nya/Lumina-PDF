import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/controls.dart';
import 'package:lumina_pdf/design/navigation.dart';
import 'package:lumina_pdf/design/overlays.dart';
import 'package:lumina_pdf/design/theme.dart';

const clear = GlassThemeData(
  brightness: Brightness.light,
  tint: Colors.white,
  tintOpacity: 0,
  opaqueColor: Colors.white,
  blurSigma: 0,
  saturation: 1,
  refraction: true,
  enabled: true,
);

const desaturate = GlassThemeData(
  brightness: Brightness.light,
  tint: Colors.white,
  tintOpacity: 0,
  opaqueColor: Colors.white,
  blurSigma: 0,
  saturation: 0,
  refraction: true,
  enabled: true,
);

void nearRgb(List<int> rgb, List<int> expected) {
  for (var i = 0; i < 3; i++) {
    expect(rgb[i], closeTo(expected[i], 3));
  }
}

Widget scene(Widget child, {GlassThemeData theme = clear, Key? boundary}) => MaterialApp(
  theme: buildLuminaTheme(seed: const Color(0xff2266aa), brightness: theme.brightness),
  builder: (context, page) => RepaintBoundary(
    key: boundary,
    child: GlassTheme(data: theme, child: page!),
  ),
  home: Scaffold(body: RepaintBoundary(child: child)),
);

Widget pane({Color? tint, Widget? child, double radius = 0}) => LiquidGlass(
  borderRadius: radius,
  shadow: GlassShadow.none,
  rimStrength: 0,
  lensStrength: 0,
  tint: tint,
  tintOpacity: tint == null ? 0 : 1,
  child: child ?? const SizedBox.expand(),
);

Future<List<int>> pixel(WidgetTester tester, Key key, int x, int y) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      final i = (y * image.width + x) * 4;
      return [for (var k = 0; k < 3; k++) data.getUint8(i + k)];
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(LiquidGlassEngine.warmUp);

  testWidgets('returning glass matches the button material before it trades places', (tester) async {
    const key = ValueKey('material handoff');
    final theme = GlassThemeData.fromScheme(
      ColorScheme.fromSeed(seedColor: const Color(0xff8844dd), brightness: Brightness.dark),
      opaqueColor: const Color(0xff302d3a),
    );
    await tester.pumpWidget(
      scene(
        Stack(
          children: [
            const Positioned.fill(child: ColoredBox(color: Colors.white)),
            Positioned(
              top: 36,
              right: 36,
              child: GlassButton(
                icon: Icons.more_horiz,
                tooltip: 'More',
                size: 48,
                prominent: true,
                onMenu: (source, [drag]) => showGlassMenu<int>(
                  context: source,
                  anchor: globalRectOf(source),
                  drag: drag,
                  entries: const [
                    MenuItem(value: 1, label: 'First'),
                    MenuItem(value: 2, label: 'Second'),
                  ],
                ),
              ),
            ),
          ],
        ),
        theme: theme,
        boundary: key,
      ),
    );
    final button = find.byTooltip('More');
    final target = tester.getRect(button);
    final x = target.center.dx.round(), y = target.center.dy.round() - 10;
    final rest = await pixel(tester, key, x, y);
    await tester.tap(button);
    await tester.pumpAndSettle();
    final surface = find.byKey(const ValueKey('menu morph surface'));
    await tester.tapAt(const Offset(8, 300));
    await tester.pump();
    var aligned = 0;
    for (var i = 0; i < 64 && surface.evaluate().isNotEmpty; i++) {
      final box = tester.renderObject<RenderBox>(surface);
      final outline = MatrixUtils.transformRect(
        box.getTransformTo(null),
        tester.widget<GooGlass>(surface).shape.path.getBounds(),
      );
      if ((outline.topLeft - target.topLeft).distance < .2 &&
          (outline.bottomRight - target.bottomRight).distance < .2) {
        aligned++;
        final shown = await pixel(tester, key, x, y);
        for (var k = 0; k < 3; k++) {
          expect(shown[k], closeTo(rest[k], 8), reason: 'preserve the source tint at the seam');
        }
      }
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(aligned, greaterThan(3));
  });

  testWidgets('separate panes share a sample, reuse it through a move, and refresh it on repaint', (tester) async {
    final bg = ValueNotifier(Colors.red);
    final left = ValueNotifier(12.0);
    const key = ValueKey('pixels');
    final start = GlassCaptureHost.captures;
    await tester.pumpWidget(
      scene(
        Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: ValueListenableBuilder(
                  valueListenable: bg,
                  builder: (_, color, _) => ColoredBox(color: color),
                ),
              ),
            ),
            Positioned(
              left: 0,
              top: 16,
              width: 42,
              height: 38,
              child: RepaintBoundary(
                child: ValueListenableBuilder(
                  valueListenable: left,
                  builder: (_, x, child) => Transform.translate(offset: Offset(x, 0), child: child),
                  child: pane(),
                ),
              ),
            ),
            Positioned(left: 400, top: 16, width: 42, height: 38, child: pane()),
          ],
        ),
        boundary: key,
      ),
    );
    await tester.pumpAndSettle();
    expect(GlassCaptureHost.captures - start, 1);
    expect(await pixel(tester, key, 24, 29), [244, 67, 54]);
    final beforeMove = GlassCaptureHost.captures;
    left.value = 17;
    await tester.pump();
    expect(GlassCaptureHost.captures, beforeMove);
    bg.value = Colors.blue;
    await tester.pump();
    expect(GlassCaptureHost.captures, beforeMove + 1);
    expect(await pixel(tester, key, 410, 25), [33, 150, 243]);
    await tester.pumpWidget(const SizedBox.shrink());
    bg.dispose();
    left.dispose();
  });

  testWidgets('a lens under opacity samples the lower glass and follows transformed coordinates', (tester) async {
    const key = ValueKey('overlap');
    final before = GlassCaptureHost.captures;
    await tester.pumpWidget(
      scene(
        Stack(
          children: [
            const Positioned.fill(child: ColoredBox(color: Color(0xff1c354a))),
            Positioned(left: 110, top: 80, width: 120, height: 80, child: pane(tint: const Color(0xff21ad69))),
            Positioned(
              left: 110,
              top: 80,
              width: 120,
              height: 80,
              child: Transform.translate(
                offset: const Offset(30, 20),
                child: Opacity(
                  opacity: .7,
                  child: GlassTheme(data: desaturate, child: pane()),
                ),
              ),
            ),
          ],
        ),
        boundary: key,
      ),
    );
    await tester.pumpAndSettle();
    expect(GlassCaptureHost.captures - before, 2);
    nearRgb(await pixel(tester, key, 170, 122), [107, 149, 128]);
    nearRgb(await pixel(tester, key, 245, 165), [43, 50, 57]);
  });

  testWidgets('the sampler magnifies widget-local coordinates and keeps the image upright', (tester) async {
    if (!LiquidGlassEngine.refractionAvailable) {
      markTestSkipped('The host Flutter tester is using its frost-only backend.');
      return;
    }
    const key = ValueKey('optics');
    await tester.pumpWidget(
      scene(
        Stack(
          children: [
            const Positioned.fill(child: ColoredBox(color: Color(0xff1938be))),
            const Positioned(left: 85, top: 26, width: 16, height: 25, child: ColoredBox(color: Color(0xffe12418))),
            const Positioned(
              left: 60,
              top: 20,
              width: 80,
              height: 60,
              child: LiquidGlass(
                borderRadius: 0,
                rimStrength: 0,
                lensStrength: 0,
                magnify: 1,
                shadow: GlassShadow.none,
                tintOpacity: 0,
                child: SizedBox.expand(),
              ),
            ),
          ],
        ),
        boundary: key,
      ),
    );
    await tester.pumpAndSettle();
    nearRgb(await pixel(tester, key, 78, 34), [225, 36, 24]);
    nearRgb(await pixel(tester, key, 78, 69), [25, 56, 190]);
  });

  testWidgets('frost keeps a smooth edge when the sample texture is downsampled', (tester) async {
    const key = ValueKey('frost-edge');
    const frost = GlassThemeData(
      brightness: Brightness.light,
      tint: Colors.white,
      tintOpacity: 0,
      opaqueColor: Colors.white,
      blurSigma: 12,
      saturation: 1,
      refraction: true,
      enabled: true,
    );
    await tester.pumpWidget(
      scene(
        Stack(
          children: [
            const Positioned.fill(child: ColoredBox(color: Colors.white)),
            const Positioned(left: 0, top: 0, bottom: 0, width: 130, child: ColoredBox(color: Colors.black)),
            Positioned(left: 40, top: 20, width: 180, height: 80, child: pane()),
          ],
        ),
        theme: frost,
        boundary: key,
      ),
    );
    await tester.pumpAndSettle();
    final result = await tester.runAsync(() async {
      final image = await tester.renderObject<RenderRepaintBoundary>(find.byKey(key)).toImage();
      try {
        final pixels = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return [for (var x = 110; x <= 150; x++) pixels.getUint8(4 * (image.width * 60 + x))];
      } finally {
        image.dispose();
      }
    });
    final edge = result!;
    expect(edge[15], inInclusiveRange(45, 125));
    expect(edge[25], inInclusiveRange(135, 215));
    for (var i = 1; i < edge.length; i++) {
      expect((edge[i] - edge[i - 1]).abs(), lessThan(18));
    }
  });

  test('all six independently positioned slabs participate in the distance field and clip', () {
    final shape = GooShape(
      [for (var i = 0; i < 6; i++) GlassPill.capsule(Rect.fromLTWH(22.0 * (i % 3), 21.0 * (i ~/ 3), 18, 17))],
      blends: const [0, 9, 9, 9, 9, 9],
    );
    for (final pill in shape.pills) {
      expect(shape.distance(pill.rect.center.dx, pill.rect.center.dy), lessThan(0));
      expect(shape.path.contains(pill.rect.center), isTrue);
    }
    expect(shape.path.contains(const Offset(77, 40)), isFalse);
  });

  testWidgets('a native-only layer falls back locally and cached images release on removal', (tester) async {
    const key = ValueKey('native-frost');
    final previous = GlassCaptureHost.liveCaptureImages;
    final change = ValueNotifier(Colors.orange);
    await tester.pumpWidget(
      scene(
        Stack(
          children: [
            Positioned.fill(
              child: ValueListenableBuilder(
                valueListenable: change,
                builder: (_, color, _) => ColoredBox(color: color),
              ),
            ),
            Positioned(
              left: 370,
              top: 25,
              width: 100,
              height: 72,
              child: ClipRect(
                child: ShaderMask(
                  shaderCallback: (r) =>
                      const LinearGradient(colors: [Color(0xffdd1122), Color(0xffdd1122)]).createShader(r),
                  blendMode: BlendMode.srcIn,
                  child: const ColoredBox(color: Colors.white),
                ),
              ),
            ),
            Positioned(left: 15, top: 25, width: 50, height: 45, child: pane()),
            Positioned(
              left: 390,
              top: 34,
              width: 45,
              height: 42,
              child: GlassTheme(data: desaturate, child: pane()),
            ),
          ],
        ),
        boundary: key,
      ),
    );
    await tester.pumpAndSettle();
    nearRgb(await pixel(tester, key, 405, 45), [62, 62, 62]);
    for (final c in [Colors.green, Colors.blue, Colors.red]) {
      change.value = c;
      await tester.pump();
      expect(GlassCaptureHost.liveCaptureImages, previous + 1);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(GlassCaptureHost.liveCaptureImages, previous);
    change.dispose();
  });

  testWidgets('a stationary held selector settles and wakes on the next drag', (tester) async {
    var builds = 0, selected = 0;
    const selector = ValueKey('selector');
    await tester.pumpWidget(
      scene(
        Center(
          child: SizedBox(
            width: 332,
            child: StatefulBuilder(
              builder: (context, setState) => LiquidSelector(
                key: selector,
                height: 56,
                padding: 5,
                count: 7,
                selectedIndex: selected,
                onSelected: (value) => setState(() => selected = value),
                itemBuilder: (_, _, _, _) {
                  builds++;
                  return const Icon(Icons.edit);
                },
              ),
            ),
          ),
        ),
      ),
    );
    final finger = await tester.startGesture(tester.getTopLeft(find.byKey(selector)) + const Offset(28, 28));
    Future<void> frames(int n) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(microseconds: 16667));
      }
    }

    await frames(120);
    builds = 0;
    await frames(60);
    expect(builds, 0);
    await finger.moveBy(const Offset(150, 0));
    await frames(10);
    await finger.moveBy(const Offset(34, 0));
    await frames(36);
    await finger.up();
    await frames(90);
    expect(selected, 4);
  });

  testWidgets('an anchored menu keeps its backdrop during its opening and closing morph', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(
      scene(
        Builder(
          builder: (context) {
            page = context;
            return const ColoredBox(color: Color(0xff476191), child: SizedBox.expand());
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    const anchor = Rect.fromLTWH(90, 50, 42, 42);
    final before = GlassCaptureHost.captures;
    final opened = showGlassMenu<String>(
      context: page,
      anchor: anchor,
      entries: const [MenuItem(value: 'x', label: '菜单项目')],
    );
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('菜单项目'), findsOneWidget);
    expect(GlassCaptureHost.captures - before, inInclusiveRange(1, 2));
    final closing = GlassCaptureHost.captures;
    Navigator.of(page).pop();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await opened;
    expect(GlassCaptureHost.captures - closing, lessThanOrEqualTo(2));
  });
}
