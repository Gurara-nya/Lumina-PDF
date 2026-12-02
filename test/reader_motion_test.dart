import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lumina_pdf/design/scrolling_title.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/design/transitions.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/models/preferences.dart';
import 'package:lumina_pdf/screens/reader_screen.dart';
import 'package:lumina_pdf/screens/shell.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';

class _Store extends StorageService {
  @override
  Future<DocumentAnnotationBundle?> loadBundleOrNull(String path) async => null;
  @override
  Future<void> saveBundle(String path, DocumentAnnotationBundle bundle) async {}
  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}
}

class _Tabs extends AppController {
  _Tabs() : super(storage: _Store());
  String? current = 'a';
  final docs = <OpenDocumentTab>[
    for (final id in ['a', 'b']) OpenDocumentTab(id: id, path: '$id.pdf', title: id, status: TabStatus.ready),
  ];
  @override
  String? get activeTabId => current;
  @override
  List<OpenDocumentTab> get openTabs => docs;
  @override
  AppPreferences get prefs => const AppPreferences(autoSaveToPdf: false);
  void select(String id) {
    current = id;
    notifyChanged(workspace: true);
  }
}

void main() {
  testWidgets('a long title rests, scrolls and stops when reduced motion is requested', (tester) async {
    Widget view(String name, bool reduced) => MaterialApp(
      builder: (c, child) => MediaQuery(
        data: MediaQuery.of(c).copyWith(disableAnimations: reduced),
        child: child!,
      ),
      home: Center(
        child: SizedBox(
          width: 78,
          child: ScrollingTitle(text: name, style: const TextStyle(fontSize: 16)),
        ),
      ),
    );
    const name = 'A long document title that cannot fit.pdf';
    await tester.pumpWidget(view(name, false));
    final at = tester.getTopLeft(find.text(name)).dx;
    await tester.pump(const Duration(milliseconds: 1000));
    expect(tester.getTopLeft(find.text(name)).dx, at);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.getTopLeft(find.text(name)).dx, lessThan(at - 5));
    await tester.pumpWidget(view(name, true));
    await tester.pump(const Duration(seconds: 3));
    expect(tester.getTopLeft(find.text(name)).dx, closeTo(at, .01));
    await tester.pumpWidget(view('Short', false));
    final short = tester.getTopLeft(find.text('Short'));
    await tester.pump(const Duration(seconds: 3));
    expect(tester.getTopLeft(find.text('Short')), short);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reader controls arrive from partial opacity instead of appearing in one frame', (tester) async {
    final app = _Tabs();
    Widget view(TabStatus status) => MaterialApp(
      theme: buildLuminaTheme(seed: Colors.blue, brightness: Brightness.light),
      home: Scaffold(
        body: ReaderScreen(
          key: const ValueKey('reader'),
          app: app,
          tab: OpenDocumentTab(id: 'a', path: 'a.pdf', title: 'Example', status: status),
          isActive: true,
          entering: true,
        ),
      ),
    );
    await tester.pumpWidget(view(TabStatus.preparing));
    await tester.pumpWidget(view(TabStatus.ready));
    double phase() => tester.widget<FadeTransition>(find.byKey(const ValueKey('reader chrome arrival'))).opacity.value;
    expect(phase(), 0);
    await tester.pump(const Duration(milliseconds: 60));
    expect(phase(), inExclusiveRange(0, 1));
    final middle = phase();
    await tester.pump(const Duration(milliseconds: 65));
    expect(phase(), greaterThan(middle));
    await tester.pump(const Duration(milliseconds: 200));
    expect(phase(), 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    app.dispose();
  });

  testWidgets('outgoing document stays paintable throughout a tab switch', (tester) async {
    final app = _Tabs();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLuminaTheme(seed: Colors.blue, brightness: Brightness.light),
        home: AppShell(app: app),
      ),
    );
    await tester.pump();
    app.select('b');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 72));
    final outgoing = tester.widget<ReaderScreen>(find.byKey(const ValueKey('reader_a'), skipOffstage: false));
    expect(outgoing.isActive, false);
    expect(outgoing.painting, true);
    expect(tester.widget<ReaderScreen>(find.byKey(const ValueKey('reader_b'))).isActive, true);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(tester.widget<ReaderScreen>(find.byKey(const ValueKey('reader_a'), skipOffstage: false)).painting, false);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    app.dispose();
  });

  testWidgets('rapid shelf changes depart from the last displayed position', (tester) async {
    Widget view(int n) => MaterialApp(
      home: Center(
        child: SizedBox(
          width: 400,
          height: 160,
          child: DirectionalSwitcher(
            index: n,
            child: Center(key: ValueKey(n), child: Text('page $n')),
          ),
        ),
      ),
    );
    await tester.pumpWidget(view(0));
    await tester.pumpWidget(view(1));
    await tester.pump(const Duration(milliseconds: 75));
    final prior = tester.getCenter(find.text('page 1'));
    await tester.pumpWidget(view(2));
    expect((tester.getCenter(find.text('page 1')) - prior).distance, lessThan(.5));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('page 2'), findsOneWidget);
    expect(find.text('page 1'), findsNothing);
  });
}
