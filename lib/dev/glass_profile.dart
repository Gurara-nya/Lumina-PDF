// Profile the real shelf and reader with generated documents. The fixture
// keeps its preferences and library separate from the user's application.
import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';

import '../models/preferences.dart';
import '../app.dart';
import '../design/glass.dart';
import '../design/controls.dart';
import '../design/surface.dart';
import '../models/document_session.dart';
import '../models/annotation.dart';
import '../services/storage_service.dart';
import '../state/app_controller.dart';
import '../widgets/reader/reader_chrome.dart';
import '../widgets/reader/text_actions.dart';

part 'open_profile.dart';

class _FixtureStorage extends StorageService {
  _FixtureStorage(this.root);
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

class _FixtureApp extends AppController {
  _FixtureApp(Directory dir) : super(storage: _FixtureStorage(dir));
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

Element _element<T extends Widget>(Element root) => _elements(root).firstWhere((e) => e.widget is T);
Future<void> _delay(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

Future<Map<String, Object>> _checkOptics() async {
  final boundaryKey = GlobalKey();
  const substrate = Color(0xff1938be), stripe = Color(0xffe12418);
  const material = GlassThemeData(
    brightness: Brightness.light,
    tint: Colors.white,
    tintOpacity: 0,
    opaqueColor: Colors.white,
    blurSigma: 0,
    saturation: 1,
    refraction: true,
    enabled: true,
  );
  runApp(
    MaterialApp(
      home: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: boundaryKey,
          child: GlassTheme(
            data: material,
            child: const SizedBox(
              width: 240,
              height: 235,
              child: Stack(
                children: [
                  Positioned.fill(child: ColoredBox(color: substrate)),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 110,
                    bottom: 0,
                    child: Row(
                      children: [
                        Expanded(
                          child: SizedBox.expand(child: ColoredBox(color: Colors.black)),
                        ),
                        Expanded(
                          child: SizedBox.expand(child: ColoredBox(color: Colors.white)),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    left: 42,
                    right: 42,
                    top: 135,
                    height: 62,
                    child: GlassTheme(
                      data: GlassThemeData(
                        brightness: Brightness.light,
                        tint: Colors.white,
                        tintOpacity: 0,
                        opaqueColor: Colors.white,
                        blurSigma: 12,
                        saturation: 1,
                        refraction: true,
                        enabled: true,
                      ),
                      child: LiquidGlass(
                        borderRadius: 0,
                        lensStrength: 0,
                        rimStrength: 0,
                        shadow: GlassShadow.none,
                        tintOpacity: 0,
                        child: SizedBox.expand(),
                      ),
                    ),
                  ),
                  Positioned(left: 85, top: 26, width: 16, height: 25, child: ColoredBox(color: stripe)),
                  Positioned(
                    left: 60,
                    top: 20,
                    width: 80,
                    height: 60,
                    child: LiquidGlass(
                      borderRadius: 0,
                      lensStrength: 0,
                      rimStrength: 0,
                      magnify: 1,
                      shadow: GlassShadow.none,
                      tintOpacity: 0,
                      child: SizedBox.expand(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await _delay(300);
  final img = await (boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
  try {
    final data = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    List<int> rgb(int x, int y) => [for (var k = 0; k < 3; k++) data.getUint8((y * img.width + x) * 4 + k)];
    final top = rgb(78, 34), bottom = rgb(78, 69);
    final edge = [for (var x = 100; x <= 140; x++) rgb(x, 166)[0]];
    final jump = [for (var i = 1; i < edge.length; i++) (edge[i] - edge[i - 1]).abs()].reduce(math.max);
    return {
      'refraction': LiquidGlassEngine.refractionAvailable,
      'upper': top,
      'lower': bottom,
      'frostAtMinus5': edge[15],
      'frostAtPlus5': edge[25],
      'frostMaxPixelStep': jump,
      'smoothFrost': edge[15] > 45 && edge[15] < 125 && edge[25] > 135 && edge[25] < 215 && jump < 18,
      'uprightMagnification': top[0] > 200 && top[2] < 55 && bottom[0] < 60 && bottom[2] > 145,
    };
  } finally {
    img.dispose();
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize();
  await LiquidGlassEngine.warmUp();
  if (const bool.fromEnvironment('LUMINA_PROFILE_OPEN')) {
    await _profileOpening();
    return;
  }
  final work = await Directory.systemTemp.createTemp('lumina-glass-profile-');
  final out = Directory(
    p.join(
      (Platform.isAndroid ? (await getExternalStorageDirectory())! : File(Platform.resolvedExecutable).parent).path,
      'glass-profile',
    ),
  );
  await out.create(recursive: true);
  final optics = await _checkOptics();
  await File(p.join(out.path, 'optics.json')).writeAsString(jsonEncode(optics), flush: true);
  final app = _FixtureApp(work);
  await app.updatePrefs((prefs) => prefs.copyWith(autoSaveToPdf: false, autoHideHud: false, libraryGrid: false));
  final doc = pw.Document();
  for (var i = 1; i <= 18; i++) {
    doc.addPage(
      pw.Page(
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text('Reading sample / $i', style: pw.TextStyle(fontSize: 24)),
            pw.SizedBox(height: 18),
            for (var row = 1; row <= 31; row++)
              pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 4),
                child: pw.Text('Section $i.$row   A line of text for reproducible scrolling and selection.'),
              ),
          ],
        ),
      ),
    );
  }
  final bytes = await doc.save();
  for (var i = 0; i < 32; i++) {
    final path = p.join(work.path, 'document-$i.pdf');
    await File(path).writeAsBytes(bytes);
    await app.restoreRecent(
      RecentDocument(
        path: path,
        title: '阅读样本 $i',
        lastOpenedAt: DateTime.utc(2026, 1, 1, 0, i),
        pageCount: 18,
        lastPage: 1,
      ),
    );
  }
  final page = GlobalKey();
  runApp(
    RepaintBoundary(
      key: page,
      child: LuminaApp(app: app),
    ),
  );
  final timings = <ui.FrameTiming>[], windows = <(String, int, int)>[];
  WidgetsBinding.instance.addTimingsCallback(timings.addAll);
  Future<void> measure(String label, Future<void> Function() task) async {
    await _delay(600);
    final start = developer.Timeline.now;
    debugPrint('GLASS_PROFILE begin $label');
    await task();
    windows.add((label, start, developer.Timeline.now));
  }

  Future<void> snapshot(String name) async {
    await WidgetsBinding.instance.endOfFrame;
    final image = await (page.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data != null) {
        await File(p.join(out.path, '$name.png'))
            .writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
      }
    } finally {
      image.dispose();
    }
  }

  try {
    await _delay(2200);
    final root = page.currentContext! as Element;
    final scroll = _elements(root)
        .whereType<StatefulElement>()
        .map((e) => e.state)
        .whereType<ScrollableState>()
        .map((s) => s.position)
        .firstWhere((s) => s.hasContentDimensions && s.maxScrollExtent > 300);
    Future<void> shelves() async {
      for (final pos in [math.min(scroll.maxScrollExtent, 900.0), 0.0]) {
        await scroll.animateTo(pos, duration: const Duration(milliseconds: 1600), curve: Curves.linear);
      }
    }

    await shelves();
    await measure('shelf', shelves);
    await snapshot('shelf');
    await app.openDocument(app.recentDocuments.first.path);
    PdfViewerController? viewer;
    for (var i = 0; i < 100 && viewer == null; i++) {
      await _delay(100);
      for (final e in _elements(root)) {
        final w = e.widget;
        if (w is PdfViewer && w.controller?.isReady == true) viewer = w.controller;
      }
    }
    if (viewer == null) throw StateError('The generated document did not become ready');
    final pdf = viewer;
    final top = _element<ReaderTopBar>(root).widget as ReaderTopBar;
    Future<void> scrollPdf() async {
      await pdf.goToPage(pageNumber: 4, duration: const Duration(milliseconds: 1600));
      await pdf.goToPage(pageNumber: 1, duration: const Duration(milliseconds: 1600));
    }

    await scrollPdf();
    await measure('reader', scrollPdf);
    await snapshot('reader');
    Offset center(Element e) {
      final box = e.renderObject! as RenderBox;
      return box.localToGlobal(box.size.center(Offset.zero));
    }

    Element label(String label) =>
        _elements(root).firstWhere((e) => e.widget is Text && (e.widget as Text).data == label);
    final target = _elements(_element<ReaderTopBar>(root))
        .firstWhere((e) => e.widget is Tooltip && (e.widget as Tooltip).message == '更多');
    var pointer = 42;
    Future<void> tapAt(Offset p) async {
      final id = ++pointer;
      GestureBinding.instance.handlePointerEvent(PointerDownEvent(pointer: id, position: p));
      await _delay(45);
      GestureBinding.instance.handlePointerEvent(PointerUpEvent(pointer: id, position: p));
      await _delay(240);
    }

    Future<void> heldMenu({bool capture = false}) async {
      final id = ++pointer;
      final origin = center(target);
      GestureBinding.instance.handlePointerEvent(PointerDownEvent(pointer: id, position: origin));
      await _delay(1050);
      final branch = center(label('导出与分享'));
      GestureBinding.instance.handlePointerEvent(
        PointerMoveEvent(pointer: id, position: branch, delta: branch - origin),
      );
      for (var tick = 0; tick < 22; tick++) {
        await _delay(50);
        if (_elements(root).any((e) => e.widget is Text && (e.widget as Text).data == '复制为 Markdown')) break;
        GestureBinding.instance.handlePointerEvent(PointerMoveEvent(pointer: id, position: branch));
      }
      await _delay(210);
      final leaf = center(label('复制为 Markdown'));
      GestureBinding.instance.handlePointerEvent(PointerMoveEvent(pointer: id, position: leaf, delta: leaf - branch));
      await _delay(160);
      if (capture) await snapshot('menu-held');
      // Release outside the menu. Keep the system clipboard untouched.
      const outside = Offset(12, 12);
      GestureBinding.instance.handlePointerEvent(
        PointerMoveEvent(pointer: id, position: outside, delta: outside - leaf),
      );
      GestureBinding.instance.handlePointerEvent(PointerUpEvent(pointer: id, position: outside));
      await _delay(390);
    }

    await heldMenu(capture: true);
    await measure('held-submenu', () async {
      for (var i = 0; i < 3; i++) {
        await heldMenu();
      }
    });
    Future<void> menu() async {
      final menuAnchor = _elements(_element<ReaderTopBar>(root))
          .firstWhere((e) => e.widget is Tooltip && (e.widget as Tooltip).message == '更多');
      top.onMore(menuAnchor);
      await _delay(570);
      final nav = Navigator.of(_element<ReaderTopBar>(root), rootNavigator: true);
      if (nav.canPop()) nav.pop();
      await _delay(420);
    }

    await measure('menu', () async {
      for (var i = 0; i < 5; i++) {
        await menu();
      }
    });
    await measure('search', () async {
      for (var i = 0; i < 8; i++) {
        top.controller.setSearchActive(i.isEven);
        await _delay(540);
      }
    });
    // Select real PDF text, then use the same controls that readers tap.
    final pageText = await pdf.document.pages.first.loadStructuredText();
    final indices = 'A line of text'.allMatches(pageText.fullText).map((m) => m.start).take(4).toList();
    if (indices.length != 4) throw StateError('Fixture text missing');
    var i = indices.first;
    Future<void> selectLine() async {
      await pdf.textSelectionDelegate.setTextSelectionPointRange(
        PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(pageText, i), PdfTextSelectionPoint(pageText, i + 13)),
      );
      for (var attempt = 0; attempt < 35; attempt++) {
        await _delay(65);
        if (_elements(root).any((e) => e.widget is TextSelectionActions)) {
          await _delay(150);
          return;
        }
      }
      final rect = pageText.charRects[i].toRectInDocument(
        page: pdf.document.pages.first,
        pageRect: pdf.layout.pageLayouts.first,
      );
      throw StateError(
        'No toolbar for ${await pdf.textSelectionDelegate.getSelectedText()} at ${pdf.documentToLocal(rect.center)} in ${pdf.viewSize}',
      );
    }

    for (final action in [TextAction.highlight, TextAction.underline, TextAction.strike, TextAction.comment]) {
      i = indices[action.index];
      await selectLine();
      final buttons = _element<TextSelectionActions>(root);
      if (action == TextAction.highlight) await snapshot('text-selection');
      final button = _elements(buttons)
          .firstWhere((e) => e.widget is Tooltip && (e.widget as Tooltip).message == action.label);
      await tapAt(center(button));
      if (action == TextAction.comment) {
        final field = _elements(root)
            .firstWhere((e) => e.widget is TextField && (e.widget as TextField).decoration?.hintText == '写下你的批注…');
        final editor = (_element<EditableText>(field) as StatefulElement).state as EditableTextState;
        editor.updateEditingValue(const TextEditingValue(text: '对照原文核实这一句。'));
        await _delay(350);
        final save = _elements(root).firstWhere(
          (e) =>
              e.widget is PillButton &&
              (e.widget as PillButton).label == '保存' &&
              (e.widget as PillButton).onPressed != null,
        );
        await tapAt(center(save));
        await _delay(440);
        final card = _elements(root).where((e) => e.widget is AnnotationPreview).firstOrNull;
        if (card == null) {
          throw StateError(
            'Preview missing: ${top.controller.annotations.length} annotations, selected ${top.controller.selectedAnnotationId}, text selection ${pdf.textSelectionDelegate.hasSelectedText}',
          );
        }
        final preview = card.widget as AnnotationPreview;
        if (preview.annotation.comment != '对照原文核实这一句。') throw StateError('Saved comment missing in preview');
        await snapshot('annotation-preview');
        top.controller.selectAnnotation(null);
        await _delay(180);
        final pageRect = pdf.layout.pageLayouts.first;
        final glyph = pageText.charRects[i + 2].toRectInDocument(page: pdf.document.pages.first, pageRect: pageRect);
        await tapAt(pdf.documentToGlobal(glyph.center)!);
        final reopenedCard = _elements(root).where((e) => e.widget is AnnotationPreview).firstOrNull;
        if (reopenedCard == null) throw StateError('Tap at ${pdf.documentToLocal(glyph.center)} did not preview ${preview.annotation.bounds}; selected=${top.controller.selectedAnnotationId}');
        final reopened = reopenedCard.widget as AnnotationPreview;
        if (reopened.annotation.id != preview.annotation.id) throw StateError('Tap did not reopen the saved comment');
        top.controller.selectAnnotation(null);
        await selectLine();
        final write = _elements(_element<TextSelectionActions>(root))
            .firstWhere((e) => e.widget is Tooltip && (e.widget as Tooltip).message == '批注');
        await tapAt(center(write));
        await _delay(260);
        await tapAt(center(label('取消')));
        await _delay(320);
        if (!top.controller.canUndo || top.controller.annotations.length != 4) {
          throw StateError('Cancelled draft changed the document');
        }
        top.controller.undo();
        if (top.controller.annotations.length != 3) throw StateError('Undo did not remove the saved comment');
        top.controller.redo();
        await pdf.textSelectionDelegate.clearTextSelection();
      } else {
        final mark = top.controller.annotations.last as TextMarkupAnnotation;
        if (mark.markupKind != action.kind || mark.rects.length != 1 || !mark.quotedText.startsWith('A line')) {
          throw StateError('Incorrect selection markup');
        }
      }
    }
    await app.updatePrefs((p) => p.copyWith(themeMode: ThemeMode.dark));
    await _delay(750);
    await snapshot('reader-dark');
    await _delay(2200);
    await measure('idle10s', () => _delay(10000));
    await _delay(1250);
    final report = <String, Object>{};
    for (final (name, start, end) in windows) {
      final samples = timings.where((t) {
        final time = t.timestampInMicroseconds(ui.FramePhase.buildStart);
        return time >= start && time <= end;
      }).toList();
      double percentile(Iterable<Duration> values, double frac) {
        final sorted = values.map((d) => d.inMicroseconds).toList()..sort();
        return sorted.isEmpty ? 0 : sorted[((sorted.length - 1) * frac).round()] / 1000;
      }

      report[name] = {
        'frames': samples.length,
        'raster50': percentile(samples.map((t) => t.rasterDuration), .5),
        'raster90': percentile(samples.map((t) => t.rasterDuration), .9),
        'ui90': percentile(samples.map((t) => t.buildDuration), .9),
      };
      if (name != 'idle10s' && samples.isEmpty) throw StateError('No timestamped frames for $name');
    }
    await File(p.join(out.path, 'timings.json'))
        .writeAsString(const JsonEncoder.withIndent('  ').convert(report), flush: true);
    if (Platform.isWindows && Platform.environment['LUMINA_GLASS_SOAK'] == '1') {
      await File(p.join(out.path, 'resize.ready')).writeAsString('ready', flush: true);
      final clock = Stopwatch()..start();
      var cycles = 0;
      while (clock.elapsed < const Duration(minutes: 10)) {
        await menu();
        cycles++;
        if (cycles % 60 == 0) debugPrint('GLASS_SOAK cycles=$cycles');
      }
      await File(p.join(out.path, 'soak.json'))
          .writeAsString(jsonEncode({'seconds': clock.elapsed.inSeconds, 'menuCycles': cycles}), flush: true);
    }
    final previousError = File(p.join(out.path, 'error.txt'));
    if (await previousError.exists()) await previousError.delete();
    debugPrint('GLASS_PROFILE completed');
  } catch (error, trace) {
    await File(p.join(out.path, 'error.txt')).writeAsString('$error\n$trace', flush: true);
    exitCode = 1;
  } finally {
    final renderPaths = app.openTabs.map((tab) => tab.renderPath).whereType<String>().toList();
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    for (final path in renderPaths) {
      await app.files.discardRenderCopy(path);
    }
    app.dispose();
    await work.delete(recursive: true);
  }
  exit(exitCode);
}
