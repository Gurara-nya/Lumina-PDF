import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/models/translation.dart';
import 'package:lumina_pdf/services/translation_service.dart';
import 'package:lumina_pdf/state/translation_controller.dart';
import 'package:lumina_pdf/widgets/reader/translation_panel.dart';
import 'package:lumina_pdf/widgets/translation_settings.dart';
import 'package:material_ui/material_ui.dart';

import 'translation_test.dart' show FakeTranslator, MemoryTranslationStore;

const _size = Size(1200, 800);
const _area = Rect.fromLTRB(8, 60, 1134, 792);
const _dockBounds = Rect.fromLTRB(14, 70, 1186, 784);
const _frame = Duration(milliseconds: 16);

Future<void> _frames(WidgetTester tester, [int n = 50]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(_frame);
  }
}

Widget _host(TranslationController c, {Rect? Function()? anchor, bool compact = false, VoidCallback? onSetup}) =>
    MaterialApp(
      theme: buildLuminaTheme(
        seed: const Color(0xff0080ff),
        brightness: Brightness.light,
      ).copyWith(platform: TargetPlatform.windows),
      home: Scaffold(
        body: Stack(
          children: [
            Positioned.fill(
              child: TranslationOverlay(
                controller: c,
                area: _area,
                dockBounds: _dockBounds,
                compact: compact,
                onSetup: onSetup ?? () {},
                anchor: anchor,
              ),
            ),
          ],
        ),
      ),
    );

final _header = find.byKey(const ValueKey('translation-header'));

Rect _window(WidgetTester tester) =>
    tester.getRect(find.ancestor(of: _header, matching: find.byType(LiquidGlass)).first);

void main() {
  late FakeTranslator translator;
  late TranslationController c;

  Future<void> setUpController({String key = 'sk-test', TranslationLayout? layout}) async {
    translator = FakeTranslator();
    c = TranslationController(
      store: MemoryTranslationStore(key: key)..layout = layout,
      translator: translator,
    );
    await c.load();
  }

  setUp(() async => setUpController());
  tearDown(() => c.dispose());

  testWidgets('a following window opens below the selection, above its toolbar near the bottom, and closes', (
    tester,
  ) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var anchor = const Rect.fromLTWH(400, 220, 260, 36);
    await tester.pumpWidget(_host(c, anchor: () => anchor));
    expect(_header, findsNothing, reason: 'closed until something is selected');

    c.show();
    c.translate('The glass bends the light behind it.');
    await _frames(tester);
    var rect = _window(tester);
    expect(
      rect.top,
      closeTo(anchor.bottom + 10, 1),
      reason: 'the toolbar sits above the selection, the translation below',
    );
    expect(rect.center.dx, closeTo(anchor.center.dx, 1));
    expect(find.byKey(const ValueKey('translation-waiting')), findsOneWidget);

    translator.streams.single
      ..add('玻璃弯折了')
      ..add('它背后的光线。');
    await _frames(tester, 3);
    expect(find.textContaining('玻璃弯折了它背后的光线。'), findsOneWidget, reason: 'text shows as it streams in');

    // Near the bottom there is no room below: it goes above the toolbar.
    await _frames(tester, 30);
    rect = _window(tester);
    anchor = const Rect.fromLTWH(400, 700, 260, 36);
    await tester.pumpWidget(_host(c, anchor: () => anchor));
    await tester.pump(_frame);
    await tester.pump(_frame);
    final gliding = _window(tester);
    await _frames(tester, 40);
    final landed = _window(tester);
    expect(landed.bottom, lessThanOrEqualTo(anchor.top - 10 - 64 + 1));
    expect(gliding.bottom, greaterThan(rect.bottom + 1), reason: 'it glides over instead of jumping');
    expect(gliding.bottom, lessThan(landed.bottom - 1));
    rect = landed;

    await tester.tap(find.byKey(const ValueKey('translation-close')));
    await _frames(tester, 30);
    expect(c.open.value, isFalse);
    expect(_header, findsNothing);
    expect(translator.cancelled, 1, reason: 'closing abandons the translation under way');
  });

  testWidgets('dragging the header pins the window where it is let go, resting on an edge it nears', (tester) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const anchor = Rect.fromLTWH(400, 220, 260, 36);
    await tester.pumpWidget(_host(c, anchor: () => anchor));
    c.show();
    c.translate('Hello');
    await _frames(tester);
    final start = _window(tester);

    final grab = tester.getRect(_header).centerLeft + const Offset(60, 0);
    final mouse = await tester.startGesture(grab, kind: PointerDeviceKind.mouse);
    await mouse.moveBy(const Offset(20, 0));
    await tester.pump(_frame);
    for (var i = 0; i < 8; i++) {
      await mouse.moveBy(const Offset(15, 10));
      await tester.pump(_frame);
    }
    // Mid-drag: the window is under the finger, not yet committed.
    // Its centre: the lifted glass is a touch larger and stretched by the
    // speed it moves at.
    final held = _window(tester);
    const moved = Offset(20 + 8 * 15, 8 * 10);
    expect(held.center.dx, closeTo(start.center.dx + moved.dx, 3), reason: 'the window stays under the finger');
    expect(held.center.dy, closeTo(start.center.dy + moved.dy, 6));
    expect(held.width, greaterThan(start.width), reason: 'lifted while held');
    expect(c.layout.value.pinned, isFalse);
    expect(find.byKey(const ValueKey('translation-dock-preview-right')), findsNothing);
    await mouse.up();
    await _frames(tester);
    expect(c.layout.value.pinned, isTrue);
    expect(c.layout.value.dock, TranslationDock.floating);
    final dropped = _window(tester);
    expect(dropped.center.dx, closeTo(held.center.dx, 2), reason: 'it stays where it was let go');
    expect(dropped.center.dy, closeTo(held.center.dy, 2));
    expect(dropped.width, lessThan(held.width), reason: 'set down again');

    // A selection elsewhere no longer moves a pinned window.
    c.translate('Another passage');
    await _frames(tester, 5);
    expect((_window(tester).topLeft - dropped.topLeft).distance, lessThan(.5));

    // Let go a little off the left edge: it rests against it.
    final grab2 = tester.getRect(_header).center;
    final again = await tester.startGesture(grab2, kind: PointerDeviceKind.mouse);
    await again.moveBy(const Offset(-30, 0));
    await tester.pump(_frame);
    await again.moveBy(Offset(-(dropped.left - _area.left) + 30 + 14, 0));
    await tester.pump(_frame);
    expect(
      find.byKey(const ValueKey('translation-dock-preview-left')),
      findsNothing,
      reason: 'the finger is far from the edge',
    );
    await again.up();
    await _frames(tester);
    expect(_window(tester).left, closeTo(_area.left, .5));
    expect(c.layout.value.alignment!.x, -1);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a window dragged into the right edge docks there, and is dragged out again', (tester) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(c, anchor: () => const Rect.fromLTWH(400, 220, 260, 36)));
    c.show();
    c.translate('Hello');
    await _frames(tester);

    final grab = tester.getRect(_header).center;
    final mouse = await tester.startGesture(grab, kind: PointerDeviceKind.mouse);
    await mouse.moveBy(const Offset(30, 0));
    await tester.pump(_frame);
    await mouse.moveTo(Offset(_area.right - 12, grab.dy + 40));
    await tester.pump(_frame);
    expect(
      find.byKey(const ValueKey('translation-dock-preview-right')),
      findsOneWidget,
      reason: 'shows where it will dock',
    );
    await mouse.up();
    await _frames(tester, 60);
    expect(c.layout.value.dock, TranslationDock.right);
    expect(find.byKey(const ValueKey('translation-dock-preview-right')), findsNothing);
    final dock = TranslationOverlay.dockRect(TranslationDock.right, _dockBounds, c.layout.value.dockExtent);
    final docked = _window(tester);
    expect(docked.left, closeTo(dock.left, 1));
    expect(docked.top, closeTo(dock.top, 1));
    expect(docked.height, closeTo(dock.height, 1));

    // Its inner edge resizes it.
    final edge = tester.getRect(find.byKey(const ValueKey('translation-edge')));
    final resize = await tester.startGesture(edge.center, kind: PointerDeviceKind.mouse);
    await resize.moveBy(const Offset(-20, 0));
    await tester.pump(_frame);
    await resize.moveBy(const Offset(-40, 0));
    await tester.pump(_frame);
    expect(_window(tester).left, closeTo(dock.left - 60, 3), reason: 'follows the pointer while held');
    await resize.up();
    await _frames(tester, 10);
    expect(c.layout.value.dockExtent, closeTo(dock.width + 60, 3));

    // Out of the dock by its header: floating at the floating size.
    final out = await tester.startGesture(tester.getRect(_header).center, kind: PointerDeviceKind.mouse);
    await out.moveBy(const Offset(-30, 0));
    await tester.pump(_frame);
    await out.moveBy(const Offset(-400, 120));
    await tester.pump(_frame);
    expect(_window(tester).width, closeTo(c.layout.value.width, 12), reason: 'the floating size, lifted');
    await out.up();
    await _frames(tester);
    expect(c.layout.value.dock, TranslationDock.floating);
    expect(c.layout.value.pinned, isTrue);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the corner resizes a pinned window', (tester) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await setUpController(layout: const TranslationLayout(pinned: true, alignment: Alignment(0, 0)));
    await tester.pumpWidget(_host(c));
    c.show();
    await _frames(tester);
    final before = _window(tester);
    expect(before.size, const Size(TranslationLayout.defaultWidth, TranslationLayout.defaultHeight));
    expect(before.center.dx, closeTo(_area.center.dx, 1));
    final corner = tester.getRect(find.byKey(const ValueKey('translation-corner'))).center;
    final g = await tester.startGesture(corner, kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(30, 20));
    await tester.pump(_frame);
    await g.moveBy(const Offset(50, 30));
    await tester.pump(_frame);
    expect(_window(tester).width, closeTo(before.width + 80, 2));
    await g.up();
    await _frames(tester, 10);
    expect(c.layout.value.width, closeTo(before.width + 80, 2));
    expect(c.layout.value.height, closeTo(before.height + 50, 2));
    expect(_window(tester).topLeft, before.topLeft, reason: 'its other corner stays put');
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('failures offer a retry and the settings; without a key it asks for one', (tester) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var setups = 0;
    await tester.pumpWidget(_host(c, onSetup: () => setups++));
    c.updateLayout((l) => l.copyWith(pinned: true));
    c.show();
    c.translate('Hello');
    translator.streams.single.addError(
      const TranslationException(
        TranslationFailure.network,
        '无法连接到 api.openai.com，请检查网络或代理',
        detail: 'Connection refused',
      ),
    );
    await _frames(tester, 20);
    expect(find.byKey(const ValueKey('translation-error')), findsOneWidget);
    expect(find.text('Connection refused'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await _frames(tester, 3);
    expect(translator.requests, hasLength(2));
    await tester.tap(find.byKey(const ValueKey('translation-close')));
    await _frames(tester, 20);

    await c.setApiKey('');
    c.show();
    await _frames(tester, 20);
    expect(find.text('设置翻译服务'), findsOneWidget);
    await tester.tap(find.text('设置翻译服务'));
    expect(setups, 1);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('on a phone a window dragged to the bottom docks there and its grabber resizes it', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const area = Rect.fromLTRB(8, 80, 392, 792);
    const bounds = Rect.fromLTRB(10, 80, 390, 790);
    Widget phone() => MaterialApp(
      theme: buildLuminaTheme(
        seed: const Color(0xff0080ff),
        brightness: Brightness.light,
      ).copyWith(platform: TargetPlatform.android),
      home: Scaffold(
        body: Stack(
          children: [
            Positioned.fill(
              child: TranslationOverlay(
                controller: c,
                area: area,
                dockBounds: bounds,
                compact: true,
                onSetup: () {},
                anchor: () => const Rect.fromLTWH(40, 200, 300, 30),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(phone());
    c.show();
    c.translate('Hello');
    await _frames(tester);
    final finger = await tester.startGesture(tester.getRect(_header).center);
    await finger.moveBy(const Offset(0, 30));
    await tester.pump(_frame);
    await finger.moveTo(const Offset(200, 780));
    await tester.pump(_frame);
    expect(find.byKey(const ValueKey('translation-dock-preview-bottom')), findsOneWidget);
    await finger.up();
    await _frames(tester, 60);
    expect(c.layout.value.dock, TranslationDock.bottom);
    final docked = _window(tester);
    expect(docked.bottom, closeTo(bounds.bottom, 1));
    expect(docked.width, closeTo(bounds.width, 1));

    final grabber = tester.getRect(find.byKey(const ValueKey('translation-grabber'))).center;
    final pull = await tester.startGesture(grabber);
    await pull.moveBy(const Offset(0, -30));
    await tester.pump(_frame);
    await pull.moveBy(const Offset(0, -50));
    await tester.pump(_frame);
    await pull.up();
    await _frames(tester, 10);
    expect(c.layout.value.dockExtent, closeTo(docked.height + 80, 3));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the glossary editor adds, edits, pastes and removes terms', (tester) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLuminaTheme(seed: const Color(0xff0080ff), brightness: Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    final done = showGlossaryEditor(context, c);
    await _frames(tester, 30);
    await tester.enterText(find.byKey(const ValueKey('glossary-term-field')), 'shader');
    await tester.enterText(find.byKey(const ValueKey('glossary-translation-field')), '着色器');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('glossary-add')));
    await _frames(tester, 10);
    expect(find.byKey(const ValueKey('glossary-row-shader')), findsOneWidget);

    // The same term again updates it.
    await tester.enterText(find.byKey(const ValueKey('glossary-term-field')), 'Shader');
    await tester.enterText(find.byKey(const ValueKey('glossary-translation-field')), '着色程序');
    await tester.pump();
    expect(find.text('更新'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('glossary-add')));
    await _frames(tester, 10);

    // Pasted as lines.
    await tester.tap(find.byKey(const ValueKey('glossary-mode')));
    await _frames(tester, 20);
    final bulk = find.byKey(const ValueKey('glossary-bulk-field'));
    expect(tester.widget<TextField>(bulk).controller!.text, 'Shader = 着色程序');
    await tester.enterText(bulk, 'Shader = 着色程序\nmesh → 网格\nbias: 偏置');
    await tester.tap(find.byKey(const ValueKey('glossary-mode')));
    await _frames(tester, 20);
    expect(find.byKey(const ValueKey('glossary-row-mesh')), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byKey(const ValueKey('glossary-row-bias')), matching: find.byTooltip('删除')),
    );
    await _frames(tester, 10);
    await tester.tap(find.byKey(const ValueKey('glossary-save')));
    await _frames(tester, 30);
    await done;
    expect(c.settings.glossary, const [GlossaryEntry('Shader', '着色程序'), GlossaryEntry('mesh', '网格')]);
  });

  testWidgets('presets go into the requirements and come out again', (tester) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLuminaTheme(seed: const Color(0xff0080ff), brightness: Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    final done = showTranslationRequirements(context, c);
    await _frames(tester, 30);
    final field = find.byKey(const ValueKey('translation-requirements-field'));
    await tester.tap(find.byKey(const ValueKey('preset-academic')));
    await tester.tap(find.byKey(const ValueKey('preset-computing')));
    await _frames(tester, 10);
    expect(
      tester.widget<TextField>(field).controller!.text,
      '${TranslationPreset.academic.text}\n${TranslationPreset.computing.text}',
    );
    await tester.tap(find.byKey(const ValueKey('preset-academic')));
    await _frames(tester, 10);
    expect(tester.widget<TextField>(field).controller!.text, TranslationPreset.computing.text);
    await tester.enterText(field, '${TranslationPreset.computing.text}\n缩写保留英文。');
    await tester.tap(find.text('保存'));
    await _frames(tester, 30);
    await done;
    expect(c.settings.instructions, '${TranslationPreset.computing.text}\n缩写保留英文。');
  });

  testWidgets('terms used for a passage show under it, and a word goes into the glossary from the window', (
    tester,
  ) async {
    tester.view.physicalSize = _size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await c.updateSettings((s) => s.copyWith(glossary: const [GlossaryEntry('glass', '玻璃')]));
    await tester.pumpWidget(_host(c, anchor: () => const Rect.fromLTWH(400, 220, 260, 36)));
    c.show();
    c.translate('The glass bends light.');
    await _frames(tester);
    expect(find.text('glass → 玻璃'), findsOneWidget);
    translator.streams.single.add('玻璃弯折光线。');
    await translator.streams.single.close();
    await _frames(tester, 20);

    c.translate('refraction');
    translator.streams.last.add('折射；折光\n/rɪˈfrækʃn/ n.');
    await translator.streams.last.close();
    await _frames(tester, 30);
    await tester.tap(find.byTooltip('翻译窗口选项'));
    await _frames(tester, 30);
    await tester.tap(find.text('加入术语表…'));
    await _frames(tester, 40);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('glossary-term-field'))).controller!.text, 'refraction');
    expect(tester.widget<TextField>(find.byKey(const ValueKey('glossary-translation-field'))).controller!.text, '折射');
    await tester.tap(find.byKey(const ValueKey('glossary-add')));
    await _frames(tester, 10);
    await tester.tap(find.byKey(const ValueKey('glossary-save')));
    await _frames(tester, 40);
    expect(c.settings.glossary, const [GlossaryEntry('refraction', '折射'), GlossaryEntry('glass', '玻璃')]);
    await tester.pump(const Duration(seconds: 1));
  });
}
