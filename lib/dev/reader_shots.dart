// Visual QA for the reader: opens a generated PDF in the real reader, selects
// text with a simulated touch (so handles appear), and saves light, dark and
// night-page screenshots. Nothing here runs in the shipped app.
//
//   flutter run -d windows -t lib/dev/reader_shots.dart --dart-define=SHOTS_OUT=<dir>
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';

import '../app.dart';
import '../design/glass.dart';
import '../models/document_session.dart';
import '../models/preferences.dart';
import '../services/storage_service.dart';
import '../state/app_controller.dart';
import '../widgets/reader/liquid_text_selection.dart';
import '../widgets/reader/reader_chrome.dart';
import '../widgets/reader/text_actions.dart';

const _out = String.fromEnvironment('SHOTS_OUT');

class _ShotStorage extends StorageService {
  _ShotStorage(this.root);
  final Directory root;
  @override
  Future<void> savePreferences(AppPreferences prefs) async {}
  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}
  @override
  Future<void> saveActivity(Map<String, int> activity) async {}
  @override
  Future<DocumentAnnotationBundle?> loadBundleOrNull(String filePath) async => null;
  @override
  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) async {}
  @override
  Future<Directory> subDir(String name) => Directory(p.join(root.path, name)).create(recursive: true);
}

class _ShotApp extends AppController {
  _ShotApp(Directory dir) : super(storage: _ShotStorage(dir));
  @override
  bool get initialized => true;
}

Iterable<Element> _elements(Element root) sync* {
  yield root;
  final children = <Element>[];
  root.visitChildElements(children.add);
  for (final child in children) {
    yield* _elements(child);
  }
}

Future<void> _delay(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

const _paragraph =
    'Liquid glass should feel like part of the page, not a sticker placed on top of it. '
    'Selected words keep their ink crisp and legible, while the tint follows the accent '
    'colour used by every other control in the application. Handles stay small, precise, '
    'and easy to grab with a finger or a stylus.';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize();
  await LiquidGlassEngine.warmUp();
  final work = await Directory.systemTemp.createTemp('lumina-reader-shots-');
  final out = Directory(_out.isNotEmpty ? _out : p.join(File(Platform.resolvedExecutable).parent.path, 'reader-shots'));
  await out.create(recursive: true);

  final app = _ShotApp(work);
  await app.updatePrefs((prefs) => prefs.copyWith(autoSaveToPdf: false, autoHideHud: false, libraryGrid: false));
  final doc = pw.Document();
  for (var i = 1; i <= 3; i++) {
    doc.addPage(
      pw.Page(
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text('Chapter $i  Reading with Lumina', style: pw.TextStyle(fontSize: 22)),
            pw.SizedBox(height: 14),
            for (var k = 0; k < 4; k++) ...[
              pw.Text(_paragraph, style: const pw.TextStyle(fontSize: 12, lineSpacing: 3)),
              pw.SizedBox(height: 10),
            ],
            for (var row = 1; row <= 8; row++)
              pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 4),
                child: pw.Text('Section $i.$row   A line of text for reproducible scrolling and selection.'),
              ),
          ],
        ),
      ),
    );
  }
  final path = p.join(work.path, 'shots.pdf');
  await File(path).writeAsBytes(await doc.save());
  await app.restoreRecent(
    RecentDocument(path: path, title: '阅读样本', lastOpenedAt: DateTime.utc(2026, 1, 1), pageCount: 3, lastPage: 1),
  );

  final boundary = GlobalKey();
  runApp(RepaintBoundary(key: boundary, child: LuminaApp(app: app)));

  Future<void> snapshot(String name) async {
    await WidgetsBinding.instance.endOfFrame;
    await _delay(60);
    await WidgetsBinding.instance.endOfFrame;
    final image = await (boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data != null) {
        await File(p.join(out.path, '$name.png'))
            .writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      }
    } finally {
      image.dispose();
    }
    debugPrint('READER_SHOTS saved $name');
  }

  var pointer = 900;
  try {
    await _delay(1800);
    final root = boundary.currentContext! as Element;

    // Switching tabs, slowed down five times: the page left slides off on
    // top of the next, which waits in place underneath.
    timeDilation = 5;
    app.showPage(ShellPage.settings);
    var strip = 0;
    for (final wait in [0, 90, 120, 160, 260]) {
      await _delay(wait);
      await snapshot('00-switch-${++strip}');
    }
    timeDilation = 1;
    await _delay(700);
    app.showPage(ShellPage.library);
    await _delay(1200);

    await app.openDocument(app.recentDocuments.first.path);
    PdfViewerController? viewer;
    for (var i = 0; i < 120 && viewer == null; i++) {
      await _delay(100);
      for (final e in _elements(root)) {
        final w = e.widget;
        if (w is PdfViewer && w.controller?.isReady == true) viewer = w.controller;
      }
    }
    if (viewer == null) throw StateError('The generated document did not become ready');
    final pdf = viewer;
    await _delay(1600);
    await snapshot('01-reader');

    final pageText = await pdf.document.pages.first.loadStructuredText();
    final full = pageText.fullText;
    Offset globalOfChar(int index) {
      final rect = pageText.charRects[index].toRectInDocument(
        page: pdf.document.pages.first,
        pageRect: pdf.layout.pageLayouts.first,
      );
      return pdf.documentToGlobal(rect.center)!;
    }

    Future<void> touchLongPress(Offset at) async {
      final id = ++pointer;
      GestureBinding.instance.handlePointerEvent(
        PointerDownEvent(pointer: id, position: at, kind: PointerDeviceKind.touch),
      );
      await _delay(720);
      GestureBinding.instance.handlePointerEvent(
        PointerUpEvent(pointer: id, position: at, kind: PointerDeviceKind.touch),
      );
      await _delay(320);
    }

    Future<void> waitForToolbar() async {
      for (var attempt = 0; attempt < 40; attempt++) {
        await _delay(60);
        if (_elements(root).any((e) => e.widget is TextSelectionActions)) break;
      }
      await _delay(520);
    }

    // A multi-line selection that starts and ends mid-line.
    final start = full.indexOf('feel like part');
    final end = full.indexOf('every other control') + 'every other control'.length - 1;
    Future<void> selectMulti() async {
      await touchLongPress(globalOfChar(start + 1));
      await pdf.textSelectionDelegate.setTextSelectionPointRange(
        PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(pageText, start), PdfTextSelectionPoint(pageText, end)),
      );
      await waitForToolbar();
    }

    Rect globalRectOf(Element e) {
      final box = e.findRenderObject()! as RenderBox;
      return box.localToGlobal(Offset.zero) & box.size;
    }

    // A selection action's cell, found by its semantics label.
    Rect actionRect(String label) => globalRectOf(
      _elements(root).firstWhere((e) => e.widget is Semantics && (e.widget as Semantics).properties.label == label),
    );

    void touch(PointerEvent Function(int id) event, int id) => GestureBinding.instance.handlePointerEvent(event(id));

    Future<void> slideTouch(int id, Offset from, Offset to, {int steps = 6}) async {
      for (var s = 1; s <= steps; s++) {
        touch(
          (id) => PointerMoveEvent(
            pointer: id,
            position: Offset.lerp(from, to, s / steps)!,
            delta: (to - from) / steps.toDouble(),
            kind: PointerDeviceKind.touch,
            buttons: kPrimaryButton,
          ),
          id,
        );
        await _delay(16);
      }
    }

    // Pops a glass menu only while it is the top route.
    void closeMenuShowing(String text) {
      final hit = _elements(root).where((e) => e.widget is Text && (e.widget as Text).data == text).firstOrNull;
      if (hit == null) return;
      final route = ModalRoute.of(hit);
      if (route != null && route.isCurrent && route is! PageRoute) Navigator.of(hit).pop();
    }

    // The selection toolbar pressed (the lens lifts), slid to a neighbour, and
    // held on a marker (its colours).
    Future<void> toolbarShots(String prefix, {bool colors = true}) async {
      final high = actionRect('高亮').center;
      final under = actionRect('下划线').center;
      var id = ++pointer;
      touch((id) => PointerDownEvent(pointer: id, position: high, kind: PointerDeviceKind.touch, buttons: kPrimaryButton), id);
      await _delay(140);
      await snapshot('$prefix-toolbar-press');
      await slideTouch(id, high, under);
      await _delay(160);
      await snapshot('$prefix-toolbar-slide');
      touch((id) => PointerCancelEvent(pointer: id, position: under, kind: PointerDeviceKind.touch), id);
      await _delay(450);
      if (!colors) return;
      id = ++pointer;
      touch((id) => PointerDownEvent(pointer: id, position: high, kind: PointerDeviceKind.touch, buttons: kPrimaryButton), id);
      await _delay(950);
      await snapshot('$prefix-toolbar-colors');
      // Cancel rather than release, so a missed hold can never apply a mark.
      touch((id) => PointerCancelEvent(pointer: id, position: high, kind: PointerDeviceKind.touch), id);
      await _delay(300);
      closeMenuShowing('粉色');
      await _delay(600);
    }

    // Dragging the end handle by touch brings up the loupe.
    Future<void> loupeShot(String name) async {
      final handle = _elements(root).where((e) {
        final w = e.widget;
        if (w is! CustomPaint || w.painter == null) return false;
        if (w.painter.runtimeType.toString() != '_SelectionHandlePainter') return false;
        return (w.painter as dynamic).isStart == false;
      }).firstOrNull;
      if (handle == null) {
        debugPrint('READER_SHOTS no end handle for $name');
        return;
      }
      final rect = globalRectOf(handle);
      final from = Offset(rect.center.dx, rect.bottom - 12);
      final to = from + const Offset(-64, 0);
      final id = ++pointer;
      touch((id) => PointerDownEvent(pointer: id, position: from, kind: PointerDeviceKind.touch, buttons: kPrimaryButton), id);
      await _delay(40);
      await slideTouch(id, from, to, steps: 10);
      await _delay(420);
      await snapshot(name);
      touch((id) => PointerUpEvent(pointer: id, position: to, kind: PointerDeviceKind.touch), id);
      await _delay(500);
    }

    await selectMulti();
    await snapshot('02-select-multi-touch');
    try {
      await toolbarShots('02');
      await loupeShot('02e-loupe');
    } catch (error) {
      debugPrint('READER_SHOTS toolbar/loupe shots failed: $error');
    }

    // A short single-line selection with the mouse (no handles).
    await pdf.textSelectionDelegate.clearTextSelection();
    await _delay(400);
    final second = full.indexOf('Liquid glass', start);
    final word = full.indexOf('feel like part', second);

    // A real mouse drag over two lines. pdfrx reports a selection only once
    // it has stood still for 300 ms: the outline must follow the mouse anyway,
    // and the toolbar waits for the button's release.
    {
      Rect? outline() {
        for (final e in _elements(root)) {
          final w = e.widget;
          if (w is! CustomPaint || w.painter.runtimeType.toString() != '_SelectionPainter') continue;
          final contours = ((w.painter as dynamic).contours as List).cast<ContinuousSelectionContour>();
          return contours.isEmpty ? null : contours.map((c) => c.bounds).reduce((a, b) => a.expandToInclude(b));
        }
        return null;
      }

      bool toolbarShown() =>
          _elements(root).any((e) => e.widget is AnimatedFloatingToolbar && (e.widget as AnimatedFloatingToolbar).visible);
      void send(PointerEvent event) => GestureBinding.instance.handlePointerEvent(event);

      const mouse = 6;
      final id = ++pointer;
      final from = globalOfChar(word);
      final to = globalOfChar(full.indexOf('every other control', word) + 5);
      send(PointerAddedEvent(device: mouse, position: from, kind: PointerDeviceKind.mouse));
      send(PointerHoverEvent(device: mouse, position: from, kind: PointerDeviceKind.mouse));
      await _delay(80);
      send(PointerDownEvent(pointer: id, device: mouse, position: from, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton));
      const steps = 14;
      var last = from;
      for (var s = 1; s <= steps; s++) {
        final at = Offset.lerp(from, to, s / steps)!;
        send(
          PointerMoveEvent(
            pointer: id,
            device: mouse,
            position: at,
            delta: at - last,
            kind: PointerDeviceKind.mouse,
            buttons: kPrimaryButton,
          ),
        );
        last = at;
        await _delay(16);
      }
      await WidgetsBinding.instance.endOfFrame;
      final held = outline();
      final mouseAt = pdf.documentToLocal(pdf.globalToDocument(to)!);
      debugPrint(
        'READER_SHOTS mouse drag held: outline $held reaches the mouse ${held?.inflate(6).contains(mouseAt)}, '
        'toolbar ${toolbarShown()}, selected "${pdf.textSelectionDelegate.selectedTextIfLoaded}"',
      );
      if (held == null || !held.inflate(6).contains(mouseAt)) throw StateError('The outline did not follow the mouse');
      if (toolbarShown()) throw StateError('The toolbar showed while the mouse was held');
      await snapshot('03a-mouse-drag-held');
      send(PointerUpEvent(pointer: id, device: mouse, position: to, kind: PointerDeviceKind.mouse));
      await _delay(120);
      debugPrint('READER_SHOTS mouse drag released: toolbar ${toolbarShown()}');
      if (!toolbarShown()) throw StateError('No toolbar right after the release');
      await snapshot('03a-mouse-drag-released');
      send(PointerRemovedEvent(device: mouse, position: to, kind: PointerDeviceKind.mouse));
      await pdf.textSelectionDelegate.clearTextSelection();
      await _delay(500);
    }
    final id = ++pointer;
    final mouseAt = globalOfChar(word);
    GestureBinding.instance.handlePointerEvent(PointerAddedEvent(pointer: id, position: mouseAt));
    GestureBinding.instance.handlePointerEvent(PointerHoverEvent(pointer: id, position: mouseAt));
    await _delay(60);
    await pdf.textSelectionDelegate.setTextSelectionPointRange(
      PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(pageText, word), PdfTextSelectionPoint(pageText, word + 25)),
    );
    await waitForToolbar();
    debugPrint('READER_SHOTS mouse selection: ${pdf.textSelectionDelegate.selectedTextIfLoaded}');
    await snapshot('03-select-line-mouse');
    {
      const mouse = 7;
      final over = actionRect('下划线').center;
      GestureBinding.instance.handlePointerEvent(
        PointerAddedEvent(device: mouse, position: over, kind: PointerDeviceKind.mouse),
      );
      GestureBinding.instance.handlePointerEvent(
        PointerHoverEvent(device: mouse, position: over, kind: PointerDeviceKind.mouse),
      );
      await _delay(420);
      await snapshot('03b-toolbar-hover');
      GestureBinding.instance.handlePointerEvent(
        PointerRemovedEvent(device: mouse, position: over, kind: PointerDeviceKind.mouse),
      );
      await _delay(300);
    }

    // Existing highlight next to a selection: both should read as one family.
    final top = _elements(root).firstWhere((e) => e.widget is ReaderTopBar).widget as ReaderTopBar;
    final actions = _elements(root).firstWhere((e) => e.widget is TextSelectionActions).widget as TextSelectionActions;
    actions.onAction(TextAction.highlight, TextAction.highlight.color);
    await _delay(500);
    await selectMulti();
    await snapshot('04-select-near-highlight');

    await app.updatePrefs((prefs) => prefs.copyWith(themeMode: ThemeMode.dark));
    await _delay(900);
    await snapshot('05-select-multi-dark');
    try {
      await toolbarShots('05', colors: false);
    } catch (error) {
      debugPrint('READER_SHOTS dark toolbar shots failed: $error');
    }

    top.controller.setReadingColorMode(ReadingColorMode.darkInvert);
    await _delay(900);
    await snapshot('06-select-night-page');

    top.controller.setReadingColorMode(ReadingColorMode.warmPaper);
    await app.updatePrefs((prefs) => prefs.copyWith(themeMode: ThemeMode.light));
    await _delay(900);
    await snapshot('07-select-warm-page');

    await pdf.textSelectionDelegate.clearTextSelection();
    top.controller.setReadingColorMode(ReadingColorMode.original);
    await _delay(500);
    // Text scrolled under the floating bar shows how the glass treats ink.
    final scrolled = pdf.value.clone()..translateByDouble(0, -150, 0, 1);
    await pdf.goTo(scrolled, duration: Duration.zero);
    await _delay(700);
    await snapshot('10-glass-over-text');
    await app.updatePrefs((prefs) => prefs.copyWith(themeMode: ThemeMode.dark));
    await _delay(900);
    await snapshot('11-glass-over-text-dark');
    await app.updatePrefs((prefs) => prefs.copyWith(themeMode: ThemeMode.light));
    await pdf.goToPage(pageNumber: 1, duration: Duration.zero);
    await _delay(700);
    final more = _elements(root).firstWhere((e) => e.widget is Tooltip && (e.widget as Tooltip).message == '更多');
    final moreButton = globalRectOf(more);
    // Taps the real button, so its glass turns into the menu.
    Future<void> tapMore() async {
      final id = ++pointer;
      touch((id) => PointerDownEvent(pointer: id, position: moreButton.center, kind: PointerDeviceKind.touch, buttons: kPrimaryButton), id);
      await _delay(60);
      touch((id) => PointerUpEvent(pointer: id, position: moreButton.center, kind: PointerDeviceKind.touch), id);
    }

    // The button turning into its menu and back, slowed down five times.
    timeDilation = 5;
    await tapMore();
    var frame = 0;
    for (final wait in [0, 60, 90, 120, 200, 420]) {
      await _delay(wait);
      await snapshot('08m-open-${++frame}');
    }
    timeDilation = 1;
    await _delay(600);
    await snapshot('08-more-menu');
    Future<void> menuTouchShots(String prefix) async {
      final row = actionRect('版式与护眼');
      final surface = globalRectOf(
        _elements(root).firstWhere((e) => e.widget.key == const ValueKey('menu morph surface')),
      ).deflate(32);
      final id = ++pointer;
      touch((id) => PointerDownEvent(pointer: id, position: row.center, kind: PointerDeviceKind.touch, buttons: kPrimaryButton), id);
      await _delay(260);
      await snapshot('$prefix-menu-press');
      // Dragged past the bottom edge, the glass follows the finger.
      final below = Offset(row.center.dx, surface.bottom + 70);
      await slideTouch(id, row.center, below, steps: 10);
      await _delay(220);
      await snapshot('$prefix-menu-stretch');
      touch((id) => PointerCancelEvent(pointer: id, position: below, kind: PointerDeviceKind.touch), id);
      await _delay(600);
    }

    try {
      await menuTouchShots('08');
    } catch (error) {
      debugPrint('READER_SHOTS menu touch shots failed: $error');
    }
    var nav = Navigator.of(more, rootNavigator: true);
    timeDilation = 5;
    if (nav.canPop()) nav.pop();
    frame = 0;
    for (final wait in [0, 60, 120, 200, 320, 520]) {
      await _delay(wait);
      await snapshot('08m-close-${++frame}');
    }
    timeDilation = 1;
    await _delay(800);
    await snapshot('08m-closed');
    await app.updatePrefs((prefs) => prefs.copyWith(themeMode: ThemeMode.dark));
    await _delay(900);
    await tapMore();
    await _delay(800);
    try {
      await menuTouchShots('08-dark');
    } catch (error) {
      debugPrint('READER_SHOTS dark menu shots failed: $error');
    }
    nav = Navigator.of(more, rootNavigator: true);
    if (nav.canPop()) nav.pop();
    await app.updatePrefs((prefs) => prefs.copyWith(themeMode: ThemeMode.light));
    await _delay(900);
    top.controller.setSearchActive(true);
    await _delay(700);
    await snapshot('09-search');
    debugPrint('READER_SHOTS completed');
  } catch (error, trace) {
    await File(p.join(out.path, 'error.txt')).writeAsString('$error\n$trace', flush: true);
    debugPrint('READER_SHOTS failed: $error\n$trace');
    exitCode = 1;
  } finally {
    final renderPaths = app.openTabs.map((tab) => tab.renderPath).whereType<String>().toList();
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    for (final path in renderPaths) {
      await app.files.discardRenderCopy(path);
    }
    app.dispose();
    try {
      await work.delete(recursive: true);
    } catch (_) {}
  }
  exit(exitCode);
}
