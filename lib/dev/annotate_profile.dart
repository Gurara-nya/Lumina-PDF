// Frame cost of adding annotations in the real reader: a highlight from the
// selection toolbar and a pen stroke, on a plain document and on one that
// already carries many annotations. Nothing here runs in the shipped app.
//
//   flutter build windows --profile -t lib/dev/annotate_profile.dart
//   build/windows/x64/runner/Profile/lumina_pdf.exe
//
// Optional: --dart-define=PROFILE_OUT=<dir> for annotate-profile.json, and
// --dart-define=PROFILE_VARIANT=<label> to tag the results.
import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart' hide PdfAnnotation;

import '../app.dart';
import '../design/glass.dart';
import '../models/annotation.dart';
import '../models/document_session.dart';
import '../models/preferences.dart';
import '../services/storage_service.dart';
import '../state/app_controller.dart';
import '../widgets/reader/reader_chrome.dart';
import '../widgets/reader/text_actions.dart';

const _out = String.fromEnvironment('PROFILE_OUT');
const _variant = String.fromEnvironment('PROFILE_VARIANT', defaultValue: 'current');

class _ProfileStorage extends StorageService {
  _ProfileStorage(this.root);
  final Directory root;

  @override
  Future<void> savePreferences(AppPreferences prefs) async {}

  @override
  Future<void> saveActivity(Map<String, int> activity) async {}

  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {
    final file = File(p.join(root.path, 'recent_documents.json'));
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(docs.map((e) => e.toJson()).toList()), flush: true);
  }

  @override
  Future<Directory> subDir(String name) => Directory(p.join(root.path, name)).create(recursive: true);
}

class _ProfileApp extends AppController {
  _ProfileApp(Directory dir) : super(storage: _ProfileStorage(dir));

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

Future<String> _writeDocument(Directory dir, String name, int pages) async {
  final doc = pw.Document();
  for (var i = 1; i <= pages; i++) {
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
  final path = p.join(dir.path, name);
  await File(path).writeAsBytes(await doc.save());
  return path;
}

/// Many marks spread over the document, with long ink strokes, like a
/// thoroughly annotated textbook.
List<PdfAnnotation> _heavyAnnotations(int pages) {
  final random = math.Random(7);
  final out = <PdfAnnotation>[];
  for (var i = 0; i < 420; i++) {
    final page = 1 + i % pages;
    final top = .12 + random.nextDouble() * .7;
    out.add(
      TextMarkupAnnotation(
        id: 'mark-$i',
        pageNumber: page,
        createdAt: DateTime.utc(2026, 1, 1),
        colorValue: 0xFFFFD43B,
        opacity: .5,
        author: 'Profile',
        markupKind: TextMarkupKind.highlight,
        rects: [NormRect(.1, top, .86, top + .018), NormRect(.1, top + .022, .52, top + .04)],
        quotedText: 'Liquid glass should feel like part of the page, not a sticker placed on top of it.',
        comment: i % 5 == 0 ? 'A note about this passage, long enough to wrap in the preview bubble.' : '',
      ),
    );
  }
  for (var i = 0; i < 160; i++) {
    final page = 1 + i % pages;
    final y = .1 + random.nextDouble() * .8;
    out.add(
      InkAnnotation(
        id: 'ink-$i',
        pageNumber: page,
        colorValue: 0xFF2563EB,
        opacity: 1,
        createdAt: DateTime.utc(2026, 1, 1),
        author: 'Profile',
        points: [
          for (var k = 0; k < 220; k++)
            NormPoint(.08 + k * .0038, y + math.sin(k / 9) * .012, pressure: .5 + .5 * math.sin(k / 13).abs()),
        ],
        strokeWidth: 2.6,
        isHighlighter: false,
      ),
    );
  }
  return out;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize();
  await LiquidGlassEngine.warmUp();
  final work = await Directory.systemTemp.createTemp('lumina-annotate-profile-');
  final out = Directory(_out.isNotEmpty ? _out : p.join(File(Platform.resolvedExecutable).parent.path, 'annotate-profile'));
  await out.create(recursive: true);

  final app = _ProfileApp(work);
  await app.updatePrefs((prefs) => prefs.copyWith(autoSaveToPdf: false, autoHideHud: false, libraryGrid: true));
  const pages = 40;
  final plain = await _writeDocument(work, 'plain.pdf', pages);
  final heavy = await _writeDocument(work, 'heavy.pdf', pages);
  await app.storage.saveBundle(
    heavy,
    DocumentAnnotationBundle(annotations: _heavyAnnotations(pages), bookmarks: const [], lastPage: 1, updatedAt: DateTime.utc(2026, 1, 1)),
  );
  // A library of covers behind the reader, as in daily use.
  for (var i = 0; i < 18; i++) {
    final extra = await _writeDocument(work, 'shelf-$i.pdf', 2);
    await app.restoreRecent(RecentDocument(path: extra, title: '书架样本 $i', lastOpenedAt: DateTime.utc(2025, 1, 1 + i), pageCount: 2));
  }
  await app.restoreRecent(RecentDocument(path: plain, title: '空白样本', lastOpenedAt: DateTime.utc(2026, 1, 2), pageCount: pages));
  await app.restoreRecent(
    RecentDocument(path: heavy, title: '大量批注样本', lastOpenedAt: DateTime.utc(2026, 1, 1), pageCount: pages, annotationCount: 580),
  );

  {
    // What the debounced sidecar save encodes on the UI isolate.
    final bundle = DocumentAnnotationBundle(
      annotations: _heavyAnnotations(pages),
      bookmarks: const [],
      lastPage: 1,
      updatedAt: DateTime.utc(2026, 1, 1),
    );
    final watch = Stopwatch()..start();
    final json = jsonEncode(bundle.toJson());
    debugPrint('ANNOTATE_PROFILE heavy sidecar encode ${watch.elapsedMicroseconds / 1000} ms, ${json.length ~/ 1024} KiB');
  }

  final timings = <ui.FrameTiming>[];
  WidgetsBinding.instance.addTimingsCallback(timings.addAll);
  final boundary = GlobalKey();
  runApp(RepaintBoundary(key: boundary, child: LuminaApp(app: app)));
  final results = <Map<String, Object?>>[];

  Future<Map<String, Object?>> measure(String label, Future<void> Function() action, {int settleMs = 1400}) async {
    await WidgetsBinding.instance.endOfFrame;
    await _delay(250);
    // Work outside frames (timers, I/O callbacks, JSON) still blocks the UI
    // isolate: a 2 ms ticker that arrives late shows how long it was held.
    final clock = Stopwatch()..start();
    var lastTick = 0, stallMax = 0, stalls = 0;
    final ticker = Timer.periodic(const Duration(milliseconds: 2), (_) {
      final now = clock.elapsedMicroseconds;
      final gap = now - lastTick;
      lastTick = now;
      if (gap > stallMax) stallMax = gap;
      if (gap > 16667) stalls++;
    });
    final start = developer.Timeline.now;
    await action();
    await _delay(settleMs);
    await WidgetsBinding.instance.endOfFrame;
    await _delay(200);
    ticker.cancel();
    final end = developer.Timeline.now;
    final frames = timings
        .where((f) => f.timestampInMicroseconds(ui.FramePhase.vsyncStart) >= start)
        .where((f) => f.timestampInMicroseconds(ui.FramePhase.vsyncStart) <= end)
        .toList();
    double ms(Duration d) => d.inMicroseconds / 1000;
    final build = frames.map((f) => ms(f.buildDuration)).toList()..sort();
    final raster = frames.map((f) => ms(f.rasterDuration)).toList()..sort();
    double pct(List<double> v, double q) => v.isEmpty ? 0 : v[math.min(v.length - 1, (v.length * q).floor())];
    final result = <String, Object?>{
      'variant': _variant,
      'label': label,
      'frames': frames.length,
      'uiMax': build.isEmpty ? 0 : build.last,
      'ui90': pct(build, .9),
      'rasterMax': raster.isEmpty ? 0 : raster.last,
      'raster90': pct(raster, .9),
      'stallMax': stallMax / 1000,
      'stalls': stalls,
      'vsyncMax': frames.isEmpty ? 0 : frames.map((f) => ms(f.vsyncOverhead)).reduce(math.max),
      'over16': frames.where((f) => math.max(f.buildDuration.inMicroseconds, f.rasterDuration.inMicroseconds) > 16667).length,
      'over8': frames.where((f) => math.max(f.buildDuration.inMicroseconds, f.rasterDuration.inMicroseconds) > 8333).length,
      'worst': [
        for (final f in (frames.toList()
              ..sort((a, b) => (b.buildDuration + b.rasterDuration).compareTo(a.buildDuration + a.rasterDuration)))
            .take(4))
          {
            'atMs': (f.timestampInMicroseconds(ui.FramePhase.vsyncStart) - start) / 1000,
            'ui': ms(f.buildDuration),
            'raster': ms(f.rasterDuration),
          },
      ],
    };
    results.add(result);
    debugPrint('ANNOTATE_PROFILE ${jsonEncode(result)}');
    return result;
  }

  var pointer = 4000;
  try {
    await _delay(1500);
    final root = boundary.currentContext! as Element;

    Future<(PdfViewerController, ReaderTopBar)> open(String path) async {
      await app.openDocument(path);
      PdfViewerController? viewer;
      for (var i = 0; i < 150 && viewer == null; i++) {
        await _delay(100);
        for (final e in _elements(root)) {
          final w = e.widget;
          if (w is PdfViewer && w.controller?.isReady == true && e.findAncestorWidgetOfExactType<Offstage>()?.offstage != true) {
            viewer = w.controller;
          }
        }
      }
      if (viewer == null) throw StateError('$path did not become ready');
      await _delay(1800);
      final top = _elements(root).where((e) => e.widget is ReaderTopBar).map((e) => e.widget as ReaderTopBar).firstWhere(
        (bar) => bar.title == app.activeTab?.title,
      );
      return (viewer, top);
    }

    Future<void> scenario(String name, String path) async {
      final (pdf, top) = await open(path);
      final controller = top.controller;
      final page = pdf.document.pages.first;
      final text = await page.loadStructuredText();
      Offset globalOfChar(int index) {
        final rect = text.charRects[index].toRectInDocument(page: page, pageRect: pdf.layout.pageLayouts.first);
        return pdf.documentToGlobal(rect.center)!;
      }

      int nth(String needle, int n) {
        var at = -1;
        for (var k = 0; k <= n && (k == 0 || at >= 0); k++) {
          at = text.fullText.indexOf(needle, at + 1);
        }
        return at;
      }

      for (var round = 0; round < 3; round++) {
        final from = nth('feel like part', round);
        if (from < 0) throw StateError('Sample text not found');
        final to = from + 40;
        final id = ++pointer;
        final at = globalOfChar(from + 1);
        GestureBinding.instance.handlePointerEvent(PointerDownEvent(pointer: id, position: at, kind: PointerDeviceKind.touch));
        await _delay(700);
        GestureBinding.instance.handlePointerEvent(PointerUpEvent(pointer: id, position: at, kind: PointerDeviceKind.touch));
        await pdf.textSelectionDelegate.setTextSelectionPointRange(
          PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(text, from), PdfTextSelectionPoint(text, to)),
        );
        TextSelectionActions? actions;
        for (var attempt = 0; attempt < 40 && actions == null; attempt++) {
          await _delay(60);
          actions = _elements(root).where((e) => e.widget is TextSelectionActions).map((e) => e.widget as TextSelectionActions).firstOrNull;
        }
        if (actions == null) throw StateError('No selection toolbar');
        await _delay(500);
        final before = controller.annotationCount;
        await measure('$name highlight #${round + 1}', () async {
          actions!.onAction(TextAction.highlight, TextAction.highlight.color);
          for (var i = 0; i < 40 && controller.annotationCount == before; i++) {
            await _delay(10);
          }
        });
        if (controller.annotationCount == before) throw StateError('Highlight was not added');
      }

      // Dragging the end handle by touch along a line, then down two lines.
      {
        final from = nth('Liquid glass', 1);
        final id = ++pointer;
        final at = globalOfChar(from + 1);
        GestureBinding.instance.handlePointerEvent(PointerDownEvent(pointer: id, position: at, kind: PointerDeviceKind.touch));
        await _delay(700);
        GestureBinding.instance.handlePointerEvent(PointerUpEvent(pointer: id, position: at, kind: PointerDeviceKind.touch));
        await pdf.textSelectionDelegate.setTextSelectionPointRange(
          PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(text, from), PdfTextSelectionPoint(text, from + 12)),
        );
        await _delay(700);
        final handle = _elements(root).where((e) {
          final w = e.widget;
          return w is CustomPaint &&
              w.painter?.runtimeType.toString() == '_SelectionHandlePainter' &&
              (w.painter as dynamic).isStart == false;
        }).firstOrNull;
        if (handle == null) {
          final painters = {
            for (final e in _elements(root))
              if (e.widget is CustomPaint && (e.widget as CustomPaint).painter != null)
                (e.widget as CustomPaint).painter.runtimeType.toString(),
          };
          throw StateError(
            'No end handle (selected: ${pdf.textSelectionDelegate.hasSelectedText}, '
            'routes: ${_elements(root).where((e) => e.widget is ModalBarrier).length}, painters: $painters)',
          );
        }
        final box = handle.findRenderObject()! as RenderBox;
        final rect = box.localToGlobal(Offset.zero) & box.size;
        final start = Offset(rect.center.dx, rect.bottom - 10);
        await measure('$name selection drag', () async {
          final drag = ++pointer;
          GestureBinding.instance.handlePointerEvent(
            PointerDownEvent(pointer: drag, position: start, kind: PointerDeviceKind.touch, buttons: kPrimaryButton),
          );
          var last = start;
          for (var k = 1; k <= 90; k++) {
            await _delay(8);
            final next = start + Offset(k * 3.0, k > 60 ? (k - 60) * 1.4 : 0);
            GestureBinding.instance.handlePointerEvent(
              PointerMoveEvent(pointer: drag, position: next, delta: next - last, kind: PointerDeviceKind.touch, buttons: kPrimaryButton),
            );
            last = next;
          }
          GestureBinding.instance.handlePointerEvent(PointerUpEvent(pointer: drag, position: last, kind: PointerDeviceKind.touch));
        }, settleMs: 500);
        await pdf.textSelectionDelegate.clearTextSelection();
        await _delay(400);
      }

      // Selecting with the mouse along a line, then down a few lines: the
      // outline is redrawn on every move.
      {
        const mouse = 9;
        final start = globalOfChar(nth('Liquid glass', 1) + 1);
        GestureBinding.instance.handlePointerEvent(PointerAddedEvent(device: mouse, position: start, kind: PointerDeviceKind.mouse));
        GestureBinding.instance.handlePointerEvent(PointerHoverEvent(device: mouse, position: start, kind: PointerDeviceKind.mouse));
        await _delay(100);
        var last = start;
        await measure('$name mouse selection drag', () async {
          final drag = ++pointer;
          GestureBinding.instance.handlePointerEvent(
            PointerDownEvent(pointer: drag, device: mouse, position: start, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton),
          );
          for (var k = 1; k <= 90; k++) {
            await _delay(8);
            final next = start + Offset(k * 4.0, k > 50 ? (k - 50) * 2.0 : 0);
            GestureBinding.instance.handlePointerEvent(
              PointerMoveEvent(
                pointer: drag,
                device: mouse,
                position: next,
                delta: next - last,
                kind: PointerDeviceKind.mouse,
                buttons: kPrimaryButton,
              ),
            );
            last = next;
          }
          GestureBinding.instance.handlePointerEvent(
            PointerUpEvent(pointer: drag, device: mouse, position: last, kind: PointerDeviceKind.mouse),
          );
        }, settleMs: 500);
        if (!pdf.textSelectionDelegate.hasSelectedText) throw StateError('The mouse drag selected nothing');
        GestureBinding.instance.handlePointerEvent(PointerRemovedEvent(device: mouse, position: last, kind: PointerDeviceKind.mouse));
        await pdf.textSelectionDelegate.clearTextSelection();
        await _delay(400);
      }

      // Opening and closing the more menu: the button turns into the menu.
      {
        final more = _elements(root).firstWhere(
          (e) =>
              e.widget is Tooltip &&
              (e.widget as Tooltip).message == '更多' &&
              e.findAncestorWidgetOfExactType<Offstage>()?.offstage != true,
        );
        final box = more.findRenderObject()! as RenderBox;
        final center = box.localToGlobal(box.size.center(Offset.zero));
        Future<void> tap(Offset at) async {
          final id = ++pointer;
          GestureBinding.instance.handlePointerEvent(
            PointerDownEvent(pointer: id, position: at, kind: PointerDeviceKind.touch, buttons: kPrimaryButton),
          );
          await _delay(50);
          GestureBinding.instance.handlePointerEvent(PointerUpEvent(pointer: id, position: at, kind: PointerDeviceKind.touch));
        }

        await measure('$name menu open', () => tap(center), settleMs: 700);
        await measure('$name menu close', () => tap(const Offset(300, 600)), settleMs: 800);
      }

      controller.selectTool(AnnotationTool.pen);
      await _delay(500);
      // Strokes go through the visible part of the first page.
      final visible = pdf.visibleRect.intersect(pdf.layout.pageLayouts.first);
      Offset docToGlobal(double fx, double fy) =>
          pdf.documentToGlobal(Offset(visible.left + fx * visible.width, visible.top + fy * visible.height))!;
      for (var round = 0; round < 3; round++) {
        final before = controller.annotationCount;
        final id = ++pointer;
        final y = .42 + round * .08;
        await measure('$name pen stroke #${round + 1}', () async {
          var last = docToGlobal(.15, y);
          GestureBinding.instance.handlePointerEvent(
            PointerDownEvent(pointer: id, position: last, kind: PointerDeviceKind.touch, buttons: kPrimaryButton),
          );
          for (var k = 1; k <= 36; k++) {
            await _delay(8);
            final next = docToGlobal(.15 + k * .018, y + math.sin(k / 4) * .01);
            GestureBinding.instance.handlePointerEvent(
              PointerMoveEvent(pointer: id, position: next, delta: next - last, kind: PointerDeviceKind.touch, buttons: kPrimaryButton),
            );
            last = next;
          }
          GestureBinding.instance.handlePointerEvent(PointerUpEvent(pointer: id, position: last, kind: PointerDeviceKind.touch));
        });
        if (controller.annotationCount == before) throw StateError('Pen stroke was not added');
      }
      controller.selectTool(AnnotationTool.browse);
      await _delay(400);
      // Scrolling across pages, which also reports reading progress.
      await measure('$name scroll 6 pages', () async {
        for (var i = 2; i <= 7; i++) {
          await pdf.goToPage(pageNumber: i, duration: const Duration(milliseconds: 220));
          await _delay(40);
        }
      }, settleMs: 600);
    }

    await scenario('plain', plain);
    await scenario('heavy', heavy);
    debugPrint('ANNOTATE_PROFILE completed');
    await File(p.join(out.path, 'annotate-profile-$_variant.json'))
        .writeAsString(const JsonEncoder.withIndent('  ').convert(results), flush: true);
  } catch (error, trace) {
    await File(p.join(out.path, 'error.txt')).writeAsString('$error\n$trace', flush: true);
    debugPrint('ANNOTATE_PROFILE failed: $error\n$trace');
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
