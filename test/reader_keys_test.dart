import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/models/preferences.dart';
import 'package:lumina_pdf/screens/reader_screen.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:lumina_pdf/state/reader_controller.dart';
import 'package:lumina_pdf/widgets/reader/annotation_editors.dart';
import 'package:lumina_pdf/widgets/reader/reader_chrome.dart';
import 'package:lumina_pdf/widgets/reader/tool_dock.dart';
import 'package:material_ui/material_ui.dart';

class _Storage extends StorageService {
  @override
  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) async {}
  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}
}

class _App extends AppController {
  _App() : super(storage: _Storage());
  @override
  AppPreferences get prefs => const AppPreferences(autoSaveToPdf: false);
}

OpenDocumentTab _tab() {
  final date = DateTime.utc(2026, 12, 1);
  return OpenDocumentTab(
    id: 'keys',
    path: 'keys-fixture.pdf',
    title: 'Keys.pdf',
    status: TabStatus.ready,
    initialBundle: DocumentAnnotationBundle(
      annotations: [
        StickyNoteAnnotation(
          id: 'note',
          pageNumber: 1,
          colorValue: 0xffddaa33,
          opacity: 1,
          createdAt: date,
          position: const NormPoint(.3, .4),
          content: 'keep me',
        ),
      ],
      bookmarks: const [],
      lastPage: 1,
      updatedAt: date,
    ),
  );
}

Widget _host(_App app) => MaterialApp(
  theme: buildLuminaTheme(
    seed: const Color(0xff0080ff),
    brightness: Brightness.light,
  ).copyWith(platform: TargetPlatform.windows),
  home: Scaffold(
    body: ReaderScreen(app: app, tab: _tab(), isActive: true),
  ),
);

Future<void> _frames(WidgetTester tester, [int n = 30]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key, {bool control = false, bool shift = false}) async {
  if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await _frames(tester, 3);
}

void main() {
  late _App app;
  setUp(() => app = _App());
  tearDown(() => app.dispose());

  ReaderController controllerOf(WidgetTester tester) =>
      tester.widget<ReaderTopBar>(find.byType(ReaderTopBar)).controller;

  testWidgets('the tool dock comes with a tool key or the top bar, and Esc puts tool and dock away', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(app));
    await _frames(tester);
    final c = controllerOf(tester);
    expect(find.byType(ToolDock), findsNothing, reason: 'the resting reader leaves the pane to the page');

    await _press(tester, LogicalKeyboardKey.keyP);
    await _frames(tester);
    expect(c.activeTool, AnnotationTool.pen);
    expect(find.byType(ToolDock), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.keyR);
    expect(c.activeTool, AnnotationTool.shape);
    await _press(tester, LogicalKeyboardKey.keyE);
    expect(c.activeTool, AnnotationTool.eraser);

    await _press(tester, LogicalKeyboardKey.escape);
    expect(c.activeTool, AnnotationTool.browse, reason: 'first back to browsing');
    expect(c.toolsOpen, isTrue);
    await _press(tester, LogicalKeyboardKey.escape);
    await _frames(tester);
    expect(c.toolsOpen, isFalse, reason: 'then the dock goes');
    expect(find.byType(ToolDock), findsNothing);

    // The top bar's toggle.
    final toggle = find.byTooltip('批注工具：钢笔、荧光笔、图形、便签… (P)');
    expect(toggle, findsOneWidget);
    await tester.tap(toggle);
    await _frames(tester);
    expect(c.toolsOpen, isTrue);
    expect(find.byType(ToolDock), findsOneWidget);
    await tester.tap(find.byTooltip('收起批注工具 (Esc)'));
    await _frames(tester);
    expect(c.toolsOpen, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('keys typed into the search field stay in it', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(app));
    await _frames(tester);
    final c = controllerOf(tester);
    await _frames(tester);
    c.selectAnnotation('note');
    await _press(tester, LogicalKeyboardKey.keyF, control: true);
    await _frames(tester, 20);
    final field = find.byType(TextField);
    expect(field, findsOneWidget);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    await tester.enterText(field, 'shape');
    await _frames(tester, 2);

    // Backspace, Delete and letters that are reader shortcuts edit the text.
    await _press(tester, LogicalKeyboardKey.backspace);
    expect(tester.widget<TextField>(field).controller!.text, 'shap');
    await _press(tester, LogicalKeyboardKey.keyP);
    expect(c.activeTool, AnnotationTool.browse, reason: 'P typed into the field picks no pen');
    expect(c.annotations.any((a) => a.id == 'note'), isTrue, reason: 'nothing was deleted');

    // Ctrl+F from the page puts the keyboard back in the field.
    tester
        .widget<Focus>(find.byWidgetPredicate((w) => w is Focus && w.focusNode?.debugLabel == 'reader'))
        .focusNode!
        .requestFocus();
    await _frames(tester, 2);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
    await _press(tester, LogicalKeyboardKey.keyF, control: true);
    await _frames(tester, 3);
    final input = tester.widget<TextField>(field);
    expect(input.focusNode!.hasFocus, isTrue);
    expect(input.controller!.selection, TextSelection(baseOffset: 0, extentOffset: input.controller!.text.length));

    // Esc still closes search from the field.
    await _press(tester, LogicalKeyboardKey.escape);
    await _frames(tester, 40);
    expect(c.searchActive, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the page-number field starts selected, so typing replaces it', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    final result = showJumpToPage(context, current: 12, count: 300);
    await tester.pumpAndSettle();
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.controller.text, '12');
    expect(field.controller.selection, const TextSelection(baseOffset: 0, extentOffset: 2));
    await tester.enterText(find.byType(EditableText), '45');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(await result, 45);
  });
}
