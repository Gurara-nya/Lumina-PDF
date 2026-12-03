import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/design/transitions.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/models/preferences.dart';
import 'package:lumina_pdf/screens/library_screen.dart';
import 'package:lumina_pdf/screens/reader_screen.dart';
import 'package:lumina_pdf/screens/shell.dart';
import 'package:lumina_pdf/services/document_file_service.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:material_ui/material_ui.dart';

class _Page extends StatefulWidget {
  const _Page(this.name, {super.key});
  final String name;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  static var built = 0;
  late final int serial = ++built;

  @override
  Widget build(BuildContext context) => ColoredBox(color: Colors.white, child: Center(child: Text('${widget.name} #$serial')));
}

class _Store extends StorageService {
  @override
  Future<DocumentAnnotationBundle?> loadBundleOrNull(String path) async => null;
  @override
  Future<void> saveBundle(String path, DocumentAnnotationBundle bundle) async {}
  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}
  @override
  Future<void> saveActivity(Map<String, int> activity) async {}
}

class _Reading extends AppController {
  _Reading() : super(storage: _Store());
  String? current = 'a';
  final docs = [OpenDocumentTab(id: 'a', path: 'a.pdf', title: 'a', status: TabStatus.ready)];
  @override
  String? get activeTabId => current;
  @override
  List<OpenDocumentTab> get openTabs => docs;
  @override
  AppPreferences get prefs => const AppPreferences(autoSaveToPdf: false);
  void close() {
    current = null;
    notifyChanged(workspace: true);
  }
}

class _UnavailableFile extends DocumentFileService {
  @override
  Future<PreparedDocument> prepare(String sourcePath) async => throw const FormatException('Cannot render');
}

/// The page's slot in the deck, found even while offstage.
Finder _slot(int i) => find.byKey(ValueKey('page $i'), skipOffstage: false);

SnapshotController _snapshotOf(WidgetTester tester, int i) =>
    tester.widget<SnapshotWidget>(find.descendant(of: _slot(i), matching: find.byType(SnapshotWidget, skipOffstage: false), skipOffstage: false)).controller;

bool _offstage(WidgetTester tester, int i) =>
    tester.widget<Offstage>(find.descendant(of: _slot(i), matching: find.byType(Offstage, skipOffstage: false), skipOffstage: false).first).offstage;

({double opacity, Offset offset}) _pose(WidgetTester tester, int i) {
  final opacity = tester.widget<Opacity>(find.descendant(of: _slot(i), matching: find.byType(Opacity, skipOffstage: false), skipOffstage: false).first);
  final shift = tester.widget<Transform>(find.descendant(of: _slot(i), matching: find.byType(Transform, skipOffstage: false), skipOffstage: false).first);
  final t = shift.transform.getTranslation();
  return (opacity: opacity.opacity, offset: Offset(t.x, t.y));
}

void main() {
  Widget deck(int index) => MaterialApp(
    home: PageDeck(index: index, builder: (context, i) => _Page('p$i', key: ValueKey('p$i'))),
  );

  testWidgets('an outgoing or hidden page cannot receive keyboard focus', (tester) async {
    final nodes = [FocusNode(), FocusNode()];
    Widget fields(int index) => MaterialApp(home: Material(child: PageDeck(
      index: index,
      builder: (_, i) => TextField(focusNode: nodes[i]),
    )));
    await tester.pumpWidget(fields(0));
    nodes.first.requestFocus();
    await tester.pump();
    expect(nodes.first.hasFocus, isTrue);
    await tester.pumpWidget(fields(1));
    await tester.pump();
    nodes.last.requestFocus();
    await tester.pump();
    for (final elapsed in [const Duration(milliseconds: 40), PageDeck.leaveDuration]) {
      nodes.first.requestFocus();
      await tester.pump(elapsed);
      expect(nodes.first.canRequestFocus, isFalse);
      expect(nodes.last.hasFocus, isTrue);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    for (final node in nodes) { node.dispose(); }
  });

  testWidgets('removing the final document tab during its return disposes its reader', (tester) async {
    final app = AppController(storage: _Store(), files: _UnavailableFile());
    // An unreadable document keeps a real tab and ReaderScreen without a native PDFium renderer.
    final tab = (await tester.runAsync(() => app.openDocument('pubspec.yaml')))!;
    expect(tab.status, TabStatus.failed);
    await tester.pumpWidget(MaterialApp(
      theme: buildLuminaTheme(seed: Colors.blue, brightness: Brightness.light),
      home: AppShell(app: app),
    ));
    app.leaveReader();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final finder = find.byType(ReaderScreen, skipOffstage: false);
    final still = tester.widget<SnapshotWidget>(find.ancestor(of: finder, matching: find.byType(SnapshotWidget)).first);
    expect(still.controller.allowSnapshotting, isTrue);
    app.closeTab(tab.id);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(app.openTabs, isEmpty);
    expect(finder, findsNothing);
    expect(find.byType(LibraryScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    app.dispose();
  });

  testWidgets('a page left is frozen and moves off on top of the next, which stays put and keeps its state', (tester) async {
    _PageState.built = 0;
    await tester.pumpWidget(deck(0));
    expect(find.text('p0 #1'), findsOneWidget);

    await tester.pumpWidget(deck(1));
    await tester.pump(const Duration(milliseconds: 90));
    expect(_snapshotOf(tester, 0).allowSnapshotting, isTrue, reason: 'the page left is drawn from a still image');
    expect(_snapshotOf(tester, 1).allowSnapshotting, isFalse, reason: 'the new page is live');
    final leaving = _pose(tester, 0), arriving = _pose(tester, 1);
    expect(leaving.opacity, inExclusiveRange(0, 1));
    expect(leaving.offset.dx, lessThan(0), reason: 'moving to a later tab, the old page drifts left');
    expect(arriving.opacity, 1, reason: 'the new page is uncovered, not faded: its glass need not be re-sampled');
    expect(arriving.offset, Offset.zero, reason: 'nor moved');
    final stack = tester.widget<Stack>(find.ancestor(of: _slot(0), matching: find.byType(Stack)).first);
    final order = [for (final c in stack.children) (c.key! as ValueKey<String>).value];
    expect(order.indexOf('page 0'), greaterThan(order.indexOf('page 1')), reason: 'the page leaving is drawn on top');

    await tester.pump(const Duration(milliseconds: 400));
    expect(_offstage(tester, 0), isTrue);
    expect(_snapshotOf(tester, 0).allowSnapshotting, isFalse);

    await tester.pumpWidget(deck(0));
    await tester.pumpAndSettle();
    expect(find.text('p0 #1'), findsOneWidget, reason: 'the first page was kept, not built again');
    expect(find.text('p1 #2', skipOffstage: false), findsOneWidget);
    expect(_PageState.built, 2);
  });

  testWidgets('switching back to a page on its way out brings it straight back', (tester) async {
    _PageState.built = 0;
    await tester.pumpWidget(deck(0));
    await tester.pumpWidget(deck(1));
    await tester.pump(const Duration(milliseconds: 100));
    final halfway = _pose(tester, 0);
    await tester.pumpWidget(deck(0));
    await tester.pump(const Duration(milliseconds: 16));
    final turned = _pose(tester, 0);
    expect(turned.opacity, greaterThanOrEqualTo(halfway.opacity - .02), reason: 'it returns from where it was');
    await tester.pumpAndSettle();
    expect(_pose(tester, 0), (opacity: 1.0, offset: Offset.zero));
    expect(_snapshotOf(tester, 0).allowSnapshotting, isFalse, reason: 'live again');
    expect(_offstage(tester, 1), isTrue);
    expect(_PageState.built, 2);
  });

  testWidgets('a closing reader shrinks as a still image over a shelf that is neither scaled nor faded', (tester) async {
    final app = _Reading();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLuminaTheme(seed: Colors.blue, brightness: Brightness.light),
        home: AppShell(app: app),
      ),
    );
    await tester.pump();
    app.close();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final reader = find.byType(ReaderScreen, skipOffstage: false);
    final still = tester.widget<SnapshotWidget>(find.ancestor(of: reader, matching: find.byType(SnapshotWidget)).first);
    expect(still.controller.allowSnapshotting, isTrue);
    final shelf = find.byType(LibraryScreen, skipOffstage: false);
    for (final o in tester.widgetList<Opacity>(find.ancestor(of: shelf, matching: find.byType(Opacity)))) {
      expect(o.opacity, 1, reason: 'the shelf is dimmed from above, not faded');
    }
    for (final t in tester.widgetList<Transform>(find.ancestor(of: shelf, matching: find.byType(Transform)))) {
      expect(t.transform.getMaxScaleOnAxis(), closeTo(1, 1e-9), reason: 'nor scaled');
    }
    await tester.pump(const Duration(milliseconds: 800));
    expect(still.controller.allowSnapshotting, isFalse, reason: 'closed, the image is let go');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    app.dispose();
  });
}
