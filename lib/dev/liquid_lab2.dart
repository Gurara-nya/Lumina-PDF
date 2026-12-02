// Second liquid lab: tugged buttons, the search field pouring out of its
// button group, the menu highlight gliding under a dragged finger, the dock
// draining into its tab, and a pressed card — all driven by synthetic
// touches (no OS input), looping so a screenshot catches them mid-motion.
//
// flutter run -d windows -t lib/dev/liquid_lab2.dart
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../design/colors.dart';
import '../design/controls.dart';
import '../design/glass.dart';
import '../design/navigation.dart';
import '../design/overlays.dart';
import '../design/surface.dart';
import '../design/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassEngine.warmUp();
  runApp(const _LabApp());
}

const _dark = bool.fromEnvironment('LAB_DARK');

/// Run the menu scenario instead (opening a route cancels held touches).
const _menu = bool.fromEnvironment('LAB_MENU');

class _LabApp extends StatelessWidget {
  const _LabApp();

  @override
  Widget build(BuildContext context) {
    final theme = buildLuminaTheme(brightness: _dark ? Brightness.dark : Brightness.light, seed: AccentPreset.values.first.color);
    final glass = GlassThemeData.fromScheme(theme.colorScheme, opaqueColor: theme.colorScheme.surfaceContainerHigh);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      builder: (context, child) => GlassTheme(data: glass, child: child!),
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
  final _btnX = GlobalKey();
  final _btnY = GlobalKey();
  final _row = GlobalKey();
  final _group = GlobalKey();
  final _card = GlobalKey();
  final _menuAnchor = GlobalKey();
  final List<Timer> _timers = [];
  bool _breathOpen = false;
  bool _minimized = false;
  int _tab = 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _timers.add(Timer(const Duration(milliseconds: 700), _drive)));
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

  /// Presses at [from], drags to [to], then keeps swinging around [to].
  void _tug(int id, Offset from, Offset to, {Offset swing = Offset.zero, int period = 900}) {
    _send(PointerDownEvent(pointer: id, position: from, kind: PointerDeviceKind.touch));
    var last = from;
    var k = 0;
    const steps = 12;
    _timers.add(Timer.periodic(const Duration(milliseconds: 16), (t) {
      k++;
      final Offset next;
      if (k <= steps) {
        next = Offset.lerp(from, to, k / steps)!;
      } else if (swing != Offset.zero) {
        next = to + swing * math.sin((k - steps) * 16 / period * 2 * math.pi);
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
    if (_menu) {
      _openMenu();
      return;
    }
    final bx = _rect(_btnX), by = _rect(_btnY), row = _rect(_row), group = _rect(_group), card = _rect(_card);
    _tug(301, bx.center, bx.center + const Offset(34, 0));
    _tug(302, by.center, by.center + const Offset(0, 30));
    _tug(303, row.center, row.center + const Offset(26, 4), swing: const Offset(6, 0));
    _tug(304, Offset(group.left + group.height / 2, group.center.dy), Offset(group.left + group.height / 2 - 6, group.center.dy - 26));
    _send(PointerDownEvent(pointer: 305, position: card.center, kind: PointerDeviceKind.touch));
    // Loops that keep things moving for the screenshot.
    _timers.add(Timer.periodic(const Duration(milliseconds: 760), (_) => setState(() => _breathOpen = !_breathOpen)));
    setState(() => _minimized = true);
  }

  void _openMenu() {
    if (!mounted) return;
    unawaited(
      showGlassMenu<int>(
        context: _menuAnchor.currentContext!,
        anchor: _rect(_menuAnchor),
        entries: const [
          MenuItem(value: 1, label: '复制原文', icon: Icons.copy_rounded),
          MenuItem(value: 2, label: '导出 Markdown', icon: Icons.description_outlined),
          MenuItem(value: 3, label: '写入 PDF', icon: Icons.save_alt_rounded),
          MenuDivider(),
          MenuItem(value: 4, label: '删除批注', icon: Icons.delete_outline_rounded, destructive: true),
        ],
      ),
    );
    _timers.add(Timer(const Duration(milliseconds: 700), () {
      // Press the first row, then keep sliding between the first and last.
      final anchor = _rect(_menuAnchor);
      final x = anchor.right - 120;
      final y1 = anchor.bottom + 8 + 6 + 18;
      final y4 = y1 + 36 * 3 + 9;
      _send(PointerDownEvent(pointer: 306, position: Offset(x, y1), kind: PointerDeviceKind.touch));
      var down = true;
      var last = Offset(x, y1);
      _timers.add(Timer.periodic(const Duration(milliseconds: 230), (_) {
        down = !down;
        final next = Offset(x, down ? y1 : y4);
        _send(PointerMoveEvent(pointer: 306, position: next, delta: next - last, kind: PointerDeviceKind.touch));
        last = next;
      }));
    }));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = Theme.of(context).textTheme.labelLarge;
    Widget caption(String text) => Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(text, style: label));
    Widget title() => LiquidGlass(
      borderRadius: 22,
      variant: GlassVariant.clear,
      shadow: GlassShadow.button,
      child: const SizedBox(
        height: 44,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 18),
          child: Center(child: Text('上手指南 · 3 / 5 页', style: TextStyle(fontWeight: FontWeight.w700))),
        ),
      ),
    );
    GlassSearchMorph morph(bool open) => GlassSearchMorph(
      open: open,
      size: 44,
      leading: title(),
      items: [
        GlassGroupItem(icon: Icons.search_rounded, onPressed: () {}),
        GlassGroupItem(icon: Icons.bookmark_border_rounded, onPressed: () {}),
      ],
      field: const Row(children: [Expanded(child: Text('Liquid glass', style: TextStyle(fontSize: 15))), Icon(Icons.close_rounded)]),
    );
    return Scaffold(
      backgroundColor: context.colors.page,
      body: Stack(
        children: [
          const Positioned.fill(child: CustomPaint(painter: _Backdrop())),
          Positioned(
            left: 40,
            top: 24,
            right: 40,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Column(children: [
                  caption('Tug →'),
                  GlassButton(key: _btnX, icon: Icons.arrow_back_ios_new_rounded, size: 44, onPressed: () {}),
                ]),
                const SizedBox(width: 36),
                Column(children: [
                  caption('Tug ↓'),
                  GlassButton(key: _btnY, icon: Icons.ios_share_rounded, label: '导出', prominent: true, size: 44, onPressed: () {}),
                ]),
                const SizedBox(width: 36),
                Column(children: [
                  caption('Row: tug into neighbour'),
                  GlassActionRow(
                    key: _row,
                    size: 44,
                    items: [
                      GlassGroupItem(icon: Icons.arrow_back_ios_new_rounded, onPressed: () {}),
                      GlassGroupItem(icon: Icons.view_sidebar_outlined, onPressed: () {}),
                      GlassGroupItem(icon: Icons.filter_none_rounded, onPressed: () {}),
                    ],
                  ),
                ]),
                const SizedBox(width: 36),
                Column(children: [
                  caption('Group: tug up'),
                  GlassButtonGroup(
                    key: _group,
                    size: 44,
                    items: [
                      GlassGroupItem(icon: Icons.search_rounded, onPressed: () {}),
                      GlassGroupItem(icon: Icons.bookmark_border_rounded, onPressed: () {}),
                    ],
                  ),
                ]),
                const Spacer(),
                Column(children: [
                  caption('Menu: press, slide'),
                  GlassButton(key: _menuAnchor, icon: Icons.more_horiz_rounded, size: 44, onPressed: () {}),
                ]),
              ],
            ),
          ),
          Positioned(
            left: 40,
            top: 150,
            width: 560,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                caption('Search morph: closed · pouring · open'),
                SizedBox(height: 44, child: morph(false)),
                const SizedBox(height: 22),
                SizedBox(height: 44, child: morph(_breathOpen)),
                const SizedBox(height: 22),
                SizedBox(height: 44, child: morph(true)),
              ],
            ),
          ),
          Positioned(
            left: 660,
            top: 170,
            width: 260,
            child: SurfaceScope(
              level: SurfaceLevel.page,
              child: Panel(
                key: _card,
                onTap: () {},
                child: const SizedBox(height: 110, child: Center(child: Text('Pressed card sinks'))),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 24,
            child: Column(
              children: [
                Text('Dock draining into its tab (loops)', style: label),
                const SizedBox(height: 8),
                NavigationDock(
                  destinations: const [
                    NavDestination(icon: Icons.auto_stories_outlined, activeIcon: Icons.auto_stories_rounded, label: '书架'),
                    NavDestination(icon: Icons.edit_note_outlined, activeIcon: Icons.edit_note_rounded, label: '批注'),
                    NavDestination(icon: Icons.settings_outlined, activeIcon: Icons.settings_rounded, label: '设置'),
                  ],
                  selectedIndex: _tab,
                  onSelected: (i) => setState(() => _tab = i),
                  minimized: _minimized,
                  onExpand: () => setState(() => _minimized = false),
                ),
              ],
            ),
          ),
          Positioned(left: 40, bottom: 140, child: Text('accent ${scheme.primary.toARGB32().toRadixString(16)}', style: label)),
        ],
      ),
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
      final p = Paint()..color = colors[i % colors.length].withValues(alpha: _dark ? 0.35 : 0.45);
      final path = Path()
        ..moveTo(i * band, 0)
        ..lineTo(i * band + band * 0.5, 0)
        ..lineTo(i * band + band * 0.5 - size.height, size.height)
        ..lineTo(i * band - size.height, size.height)
        ..close();
      canvas.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(_Backdrop oldDelegate) => false;
}
