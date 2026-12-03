import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/controls.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:material_ui/material_ui.dart';

class _Kept extends StatefulWidget {
  const _Kept();

  @override
  State<_Kept> createState() => _KeptState();
}

class _KeptState extends State<_Kept> {
  static var created = 0;
  final serial = ++created;

  @override
  Widget build(BuildContext context) => Text('state $serial');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(LiquidGlassEngine.warmUp);

  testWidgets('three nested glass themes compose once and release the atlas', (tester) async {
    Widget scene(bool outer) => MaterialApp(
      home: Builder(
        builder: (context) {
          GlassThemeData glass(bool enabled) =>
              GlassThemeData.fromScheme(Theme.of(context).colorScheme, opaqueColor: Colors.white, enabled: enabled);
          return GlassTheme(
            data: glass(outer),
            child: GlassTheme(
              data: glass(false),
              child: GlassTheme(
                data: glass(true),
                child: const Stack(children: [
                  Positioned.fill(child: ColoredBox(color: Colors.blue)),
                  Positioned(left: 20, top: 20, width: 80, height: 60, child: LiquidGlass(child: SizedBox.expand())),
                ]),
              ),
            ),
          );
        },
      ),
    );
    for (final outer in [true, false, true]) {
      final captures = GlassCaptureHost.captures;
      await tester.pumpWidget(scene(outer));
      await tester.pumpAndSettle();
      expect(GlassCaptureHost.captures - captures, 1);
      expect(GlassCaptureHost.liveCaptureImages, 1);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    expect(GlassCaptureHost.liveCaptureImages, 0);
  });

  testWidgets('turning glass off and back on keeps everything below it, a control mid-glide included', (tester) async {
    _KeptState.created = 0;
    var selected = 0;
    Widget app({required bool glass}) => MaterialApp(
      home: Builder(
        builder: (context) => GlassTheme(
          data: GlassThemeData.fromScheme(Theme.of(context).colorScheme, opaqueColor: Colors.white, enabled: glass),
          child: Scaffold(
            body: Column(
              children: [
                const _Kept(),
                SizedBox(
                  width: 360,
                  child: StatefulBuilder(
                    builder: (context, setState) => SegmentedControl<int>(
                      segments: const [Segment(0, 'One'), Segment(1, 'Two'), Segment(2, 'Off')],
                      selected: selected,
                      onChanged: (v) => setState(() => selected = v),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(app(glass: true));
    final control = find.byType(SegmentedControl<int>);
    final before = tester.state(control);
    await tester.tap(find.text('Off'));
    await tester.pump(const Duration(milliseconds: 40));
    // Choosing "off" turns glass off while the thumb is still on its way.
    await tester.pumpWidget(app(glass: false));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.state(control), same(before), reason: 'the control was not rebuilt from scratch');
    expect(find.text('state 1'), findsOneWidget);
    await tester.pumpWidget(app(glass: true));
    await tester.pumpAndSettle();
    expect(tester.state(control), same(before));
    expect(find.text('state 1'), findsOneWidget);
    expect(_KeptState.created, 1);
  });
}
