// Item-to-item motion in the real app, driven by a mouse: a highlight moving
// between menu rows (across dividers and section titles), along the selection
// toolbar, the tab dock, a segmented control and button groups, plus pages
// and tools switched from their selectors. Records frame times and, where the
// highlight can be found, how it moved frame by frame. Nothing here runs in
// the shipped app.
//
//   flutter build windows --profile -t lib/dev/motion_profile.dart
//   build/windows/x64/runner/Profile/lumina_pdf.exe
//
// Optional: --dart-define=PROFILE_OUT=<dir> for motion-profile.json, and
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
import 'package:pdfrx/pdfrx.dart';

import '../app.dart';
import '../design/controls.dart';
import '../design/glass.dart';
import '../design/navigation.dart';
import '../models/document_session.dart';
import '../screens/shell.dart';
import '../models/preferences.dart';
import '../services/storage_service.dart';
import '../state/app_controller.dart';
import '../widgets/reader/reader_chrome.dart';

const _out = String.fromEnvironment('PROFILE_OUT');
const _variant = String.fromEnvironment('PROFILE_VARIANT', defaultValue: 'current');

class _Storage extends StorageService {
  _Storage(this.root);
  final Directory root;

  @override
  Future<void> savePreferences(AppPreferences prefs) async {}

  @override
  Future<void> saveActivity(Map<String, int> activity) async {}

  @override
  Future<void> saveRecentDocuments(List<RecentDocument> docs) async {}

  @override
  Future<DocumentAnnotationBundle?> loadBundleOrNull(String filePath) async => null;

  @override
  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) async {}

  @override
  Future<Directory> subDir(String name) => Directory(p.join(root.path, name)).create(recursive: true);
}

class _App extends AppController {
  _App(Directory dir) : super(storage: _Storage(dir));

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

String _type(Element e) => e.widget.runtimeType.toString();


Rect _rectOf(Element e) {
  final box = e.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

const _paragraph =
    'Liquid glass should feel like part of the page, not a sticker placed on top of it. '
    'Selected words keep their ink crisp and legible, while the tint follows the accent '
    'colour used by every other control in the application.';

Future<String> _writeDocument(Directory dir, String name, int pages) async {
  final doc = pw.Document();
  for (var i = 1; i <= pages; i++) {
    doc.addPage(
      pw.Page(
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text('Chapter $i', style: pw.TextStyle(fontSize: 22)),
            pw.SizedBox(height: 14),
            for (var k = 0; k < 4; k++) ...[
              pw.Text(_paragraph, style: const pw.TextStyle(fontSize: 12, lineSpacing: 3)),
              pw.SizedBox(height: 10),
            ],
          ],
        ),
      ),
    );
  }
  final path = p.join(dir.path, name);
  await File(path).writeAsBytes(await doc.save());
  return path;
}

/// One sample of a highlight: where it is and how strongly it shows (0–1).
typedef _Sample = ({Rect rect, double alpha});

/// How a highlight moved over a sweep. A teleport is a frame in which it
/// jumped by most of an item while showing; a blink, a dip out of sight
/// between two items.
Map<String, Object?> _glide(List<_Sample?> samples, double item) {
  var teleports = 0, blinks = 0, hidden = 0, found = 0;
  var maxStep = 0.0;
  _Sample? last;
  var shown = false, dipped = false;
  for (final s in samples) {
    if (s != null) found++;
    final visible = s != null && s.alpha >= .15;
    if (s == null || s.alpha < .05) hidden++;
    if (visible && last != null && last.alpha >= .15) {
      final step = (s.rect.center - last.rect.center).distance;
      maxStep = math.max(maxStep, step);
      if (step > item * .75) teleports++;
    }
    if (shown && !visible) dipped = true;
    if (dipped && visible) {
      blinks++;
      dipped = false;
    }
    if (visible) shown = true;
    last = s;
  }
  return {
    'probed': found > 0,
    'samples': samples.length,
    'teleports': teleports,
    'blinks': blinks,
    'hiddenFrames': hidden,
    'maxStepPx': double.parse(maxStep.toStringAsFixed(1)),
  };
}

/// The highlight keyed [key] under [root]: its rect, and its strength read
/// from its colour ([full] is the alpha it has at full strength).
/// Elements found again after the one probed was unmounted (a rebuilt
/// subtree): each is a highlight that lost its state mid-gesture.
var _remounts = 0;

_Sample? _probe(Element root, Key key, double full) {
  if (!root.mounted) {
    _remounts++;
    debugPrint('MOTION_PROFILE probed a subtree that was rebuilt');
    return null;
  }
  for (final e in _elements(root)) {
    if (e.widget.key != key) continue;
    final box = e.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    Color? color;
    for (final d in _elements(e)) {
      final w = d.widget;
      if (w is DecoratedBox) {
        final decoration = w.decoration;
        color = decoration is ShapeDecoration ? decoration.color : (decoration is BoxDecoration ? decoration.color : null);
        break;
      }
    }
    return (rect: box.localToGlobal(Offset.zero) & box.size, alpha: ((color?.a ?? 0) / full).clamp(0.0, 1.0));
  }
  return null;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize();
  await LiquidGlassEngine.warmUp();
  final work = await Directory.systemTemp.createTemp('lumina-motion-profile-');
  final out = Directory(_out.isNotEmpty ? _out : p.join(File(Platform.resolvedExecutable).parent.path, 'motion-profile'));
  await out.create(recursive: true);

  final app = _App(work);
  await app.updatePrefs((prefs) => prefs.copyWith(autoSaveToPdf: false, autoHideHud: false, libraryGrid: true));
  for (var i = 0; i < 18; i++) {
    final extra = await _writeDocument(work, 'shelf-$i.pdf', 2);
    await app.restoreRecent(RecentDocument(path: extra, title: '书架样本 $i', lastOpenedAt: DateTime.utc(2025, 1, 1 + i), pageCount: 2));
  }
  final reading = await _writeDocument(work, 'reading.pdf', 12);
  await app.restoreRecent(RecentDocument(path: reading, title: '阅读样本', lastOpenedAt: DateTime.utc(2026, 1, 2), pageCount: 12));

  final timings = <ui.FrameTiming>[];
  WidgetsBinding.instance.addTimingsCallback(timings.addAll);
  final boundary = GlobalKey();
  runApp(RepaintBoundary(key: boundary, child: LuminaApp(app: app)));
  final results = <Map<String, Object?>>[];

  Future<Map<String, Object?>> measure(
    String label,
    Future<void> Function() action, {
    int settleMs = 600,
    Map<String, Object?> Function()? extra,
  }) async {
    await WidgetsBinding.instance.endOfFrame;
    await _delay(250);
    final start = developer.Timeline.now;
    await action();
    await _delay(settleMs);
    await WidgetsBinding.instance.endOfFrame;
    await _delay(150);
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
      'over16': frames.where((f) => math.max(f.buildDuration.inMicroseconds, f.rasterDuration.inMicroseconds) > 16667).length,
      'over8': frames.where((f) => math.max(f.buildDuration.inMicroseconds, f.rasterDuration.inMicroseconds) > 8333).length,
      ...?extra?.call(),
    };
    results.add(result);
    debugPrint('MOTION_PROFILE ${jsonEncode(result)}');
    return result;
  }

  // One mouse for the whole run.
  const mouse = 11;
  var pointer = 7000;
  var mouseAt = Offset.zero;
  var added = false;
  void send(PointerEvent e) => GestureBinding.instance.handlePointerEvent(e);
  void hover(Offset at) {
    if (!added) {
      send(PointerAddedEvent(device: mouse, position: at, kind: PointerDeviceKind.mouse));
      added = true;
    }
    send(PointerHoverEvent(device: mouse, position: at, delta: at - mouseAt, kind: PointerDeviceKind.mouse));
    mouseAt = at;
  }

  Future<void> click(Offset at) async {
    hover(at);
    final id = ++pointer;
    send(PointerDownEvent(pointer: id, device: mouse, position: at, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton));
    await _delay(70);
    send(PointerUpEvent(pointer: id, device: mouse, position: at, kind: PointerDeviceKind.mouse));
  }

  // One hover step per frame, [step] pixels apart; [sample] runs after each frame.
  Future<void> sweep(Offset from, Offset to, {double step = 10, void Function()? sample}) async {
    final n = math.max(1, ((to - from).distance / step).ceil());
    for (var i = 1; i <= n; i++) {
      hover(Offset.lerp(from, to, i / n)!);
      await WidgetsBinding.instance.endOfFrame;
      sample?.call();
    }
  }

  try {
    await _delay(1500);
    final root = boundary.currentContext! as Element;
    Element find(bool Function(Element e) test) => _elements(root).firstWhere(test);

    // ---- Tab dock: hovering along it, then switching pages.
    {
      final dock = _rectOf(find((e) => e.widget is NavigationDock));
      var selector = find((e) => e.widget is LiquidSelector);
      final dockElement = find((e) => e.widget is NavigationDock);
      final shellElement = find((e) => e.widget is AppShell);
      final appElement = find((e) => e.widget is LuminaApp);
      _Sample? probeDock() {
        if (!selector.mounted) {
          _remounts++;
          debugPrint(
            'MOTION_PROFILE the dock was rebuilt: dock ${dockElement.mounted}, '
            'shell ${shellElement.mounted}, app ${appElement.mounted}',
          );
          selector = find((e) => e.widget is LiquidSelector);
        }
        return _probe(selector, const ValueKey('hover platter'), .4);
      }
      final bar = _rectOf(selector);
      final n = (selector.widget as LiquidSelector).count;
      final itemW = (bar.width - 8) / n;
      Offset tab(int i) => Offset(bar.left + 4 + itemW * (i + .5), bar.center.dy);
      final hoverSamples = <_Sample?>[];
      await measure('dock hover sweep', () async {
        await sweep(Offset(dock.left + 6, dock.center.dy), Offset(dock.right - 6, dock.center.dy), step: 6,
            sample: () => hoverSamples.add(probeDock()));
        await sweep(Offset(dock.right - 6, dock.center.dy), Offset(dock.left + 6, dock.center.dy), step: 6,
            sample: () => hoverSamples.add(probeDock()));
        hover(Offset(dock.center.dx, dock.top - 80));
      }, extra: () => _glide(hoverSamples, itemW));
      for (final (name, i) in [('annotations', 1), ('settings', 2), ('library', 0), ('settings', 2), ('annotations', 1), ('library', 0)]) {
        await measure('dock switch to $name', () => click(tab(i)), settleMs: 750);
      }
    }

    // ---- Settings: a segmented control, hovered and switched (each switch
    // restyles the whole app).
    {
      final selector = find((e) => e.widget is LiquidSelector);
      final bar = _rectOf(selector);
      final itemW = (bar.width - 8) / 3;
      await click(Offset(bar.left + 4 + itemW * 2.5, bar.center.dy));
      await _delay(900);
      final control = find((e) => _type(e).startsWith('SegmentedControl<ColorStyle>'));
      final r = _rectOf(control);
      final n = (control.widget as SegmentedControl).segments.length;
      Offset seg(int i) => Offset(r.left + 3 + (r.width - 6) / n * (i + .5), r.center.dy);
      final samples = <_Sample?>[];
      await measure('segmented hover sweep', () async {
        await sweep(Offset(r.left + 4, r.center.dy), Offset(r.right - 4, r.center.dy), step: 6,
            sample: () => samples.add(_probe(control, const ValueKey('hover platter'), .05)));
        await sweep(Offset(r.right - 4, r.center.dy), Offset(r.left + 4, r.center.dy), step: 6,
            sample: () => samples.add(_probe(control, const ValueKey('hover platter'), .05)));
        hover(Offset(r.center.dx, r.top - 60));
      }, extra: () => _glide(samples, (r.width - 6) / n));
      final current = (control.widget as SegmentedControl).segments.indexWhere((s) => s.value == (control.widget as SegmentedControl).selected);
      for (final i in [(current + 1) % n, (current + 2) % n, current]) {
        await measure('segmented switch to $i', () => click(seg(i)), settleMs: 750);
      }
      await click(Offset(bar.left + 4 + itemW * .5, bar.center.dy));
      await _delay(900);
    }

    // ---- The library's filter: hovered and switched (the grid changes).
    {
      final control = find((e) => _type(e).startsWith('SegmentedControl<LibraryFilter>'));
      final r = _rectOf(control);
      final widget = control.widget as SegmentedControl;
      final n = widget.segments.length;
      Offset seg(int i) => Offset(r.left + 3 + (r.width - 6) / n * (i + .5), r.center.dy);
      final samples = <_Sample?>[];
      await measure('filter hover sweep', () async {
        await sweep(Offset(r.left + 4, r.center.dy), Offset(r.right - 4, r.center.dy), step: 6,
            sample: () => samples.add(_probe(control, const ValueKey('hover platter'), .05)));
        await sweep(Offset(r.right - 4, r.center.dy), Offset(r.left + 4, r.center.dy), step: 6,
            sample: () => samples.add(_probe(control, const ValueKey('hover platter'), .05)));
        hover(Offset(r.center.dx, r.top - 60));
      }, extra: () => _glide(samples, (r.width - 6) / n));
      for (final i in [for (var k = 1; k < n; k++) k, 0]) {
        await measure('filter switch to $i', () => click(seg(i)), settleMs: 750);
      }
    }

    // ---- The reader, opened from its card on the shelf.
    {
      final card = find((e) => _type(e) == '_DocCard' && ((e.widget as dynamic).doc as RecentDocument).path == reading);
      await measure('open document from shelf', () => click(_rectOf(card).center), settleMs: 1600);
    }
    PdfViewerController? viewer;
    for (var i = 0; i < 150 && viewer == null; i++) {
      await _delay(100);
      for (final e in _elements(root)) {
        final w = e.widget;
        if (w is PdfViewer && w.controller?.isReady == true) viewer = w.controller;
      }
    }
    if (viewer == null) throw StateError('The reader did not become ready');
    final pdf = viewer;
    await _delay(1200);
    bool inReader(Element e) => e.findAncestorWidgetOfExactType<ReaderTopBar>() != null;

    // The top bar's separate glass drops.
    {
      final row = find((e) => e.widget is GlassActionRow && inReader(e));
      final r = _rectOf(row);
      await measure('top bar drops hover sweep', () async {
        await sweep(Offset(r.left + 2, r.center.dy), Offset(r.right - 2, r.center.dy), step: 5);
        await sweep(Offset(r.right - 2, r.center.dy), Offset(r.left + 2, r.center.dy), step: 5);
        hover(Offset(r.center.dx, r.bottom + 120));
      });
    }

    // The selection toolbar: along its actions and back, then off its edge
    // and straight back onto another action.
    {
      final text = await pdf.document.pages.first.loadStructuredText();
      final from = math.max(0, text.fullText.indexOf('glass'));
      await pdf.textSelectionDelegate.setTextSelectionPointRange(
        PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(text, from), PdfTextSelectionPoint(text, from + 30)),
      );
      Element? strip;
      for (var i = 0; i < 40 && strip == null; i++) {
        await _delay(60);
        strip = _elements(root).where((e) => _type(e) == '_ActionStrip').firstOrNull;
      }
      if (strip == null) throw StateError('No selection toolbar');
      await _delay(700);
      final r = _rectOf(strip);
      final cells = (strip.widget as dynamic).items.length as int;
      final cell = (r.width - 8) / cells;
      final samples = <_Sample?>[];
      await measure('toolbar hover sweep', () async {
        await sweep(Offset(r.left + 6, r.center.dy), Offset(r.right - 6, r.center.dy), step: 6,
            sample: () => samples.add(_probe(strip!, const ValueKey('platter'), .12)));
        await sweep(Offset(r.right - 6, r.center.dy), Offset(r.left + 6, r.center.dy), step: 6,
            sample: () => samples.add(_probe(strip!, const ValueKey('platter'), .12)));
      }, extra: () => _glide(samples, cell));
      final edge = <_Sample?>[];
      await measure('toolbar edge out and back', () async {
        final a = Offset(r.left + 4 + cell * 1.5, r.center.dy);
        await sweep(r.centerLeft + Offset(8, 0), a, step: 8, sample: () => edge.add(_probe(strip!, const ValueKey('platter'), .12)));
        await sweep(a, Offset(a.dx + cell, r.top - 16), step: 8, sample: () => edge.add(_probe(strip!, const ValueKey('platter'), .12)));
        await sweep(Offset(a.dx + cell, r.top - 16), Offset(a.dx + cell * 2, r.center.dy), step: 8,
            sample: () => edge.add(_probe(strip!, const ValueKey('platter'), .12)));
        for (var i = 0; i < 20; i++) {
          await WidgetsBinding.instance.endOfFrame;
          edge.add(_probe(strip!, const ValueKey('platter'), .12));
        }
        hover(Offset(r.center.dx, r.top - 140));
      }, extra: () => _glide(edge, cell));
      await pdf.textSelectionDelegate.clearTextSelection();
      await _delay(600);
    }

    // The more menu: down over every row (dividers and section titles too) and back up.
    {
      final more = find((e) => e.widget is Tooltip && (e.widget as Tooltip).message == '更多' && inReader(e));
      final button = _rectOf(more);
      await click(button.center);
      await _delay(900);
      final body = find((e) => _type(e).startsWith('_MenuBody'));
      final r = _rectOf(body);
      final samples = <_Sample?>[];
      await measure('menu hover sweep', () async {
        final x = r.center.dx;
        await sweep(Offset(x, r.top + 8), Offset(x, r.bottom - 8),
            sample: () => samples.add(_probe(body, const ValueKey('platter'), .12)));
        await sweep(Offset(x, r.bottom - 8), Offset(x, r.top + 8),
            sample: () => samples.add(_probe(body, const ValueKey('platter'), .12)));
      }, extra: () => _glide(samples, 36));
      // A brief trip off the menu's edge and back onto another row.
      final edge = <_Sample?>[];
      await measure('menu edge out and back', () async {
        final y = r.top + r.height * .3;
        await sweep(Offset(r.center.dx, y), Offset(r.left + 20, y), step: 12,
            sample: () => edge.add(_probe(body, const ValueKey('platter'), .12)));
        await sweep(Offset(r.left + 20, y), Offset(r.left - 24, y + 30), step: 12,
            sample: () => edge.add(_probe(body, const ValueKey('platter'), .12)));
        await sweep(Offset(r.left - 24, y + 30), Offset(r.left + 30, y + 80), step: 12,
            sample: () => edge.add(_probe(body, const ValueKey('platter'), .12)));
        for (var i = 0; i < 20; i++) {
          await WidgetsBinding.instance.endOfFrame;
          edge.add(_probe(body, const ValueKey('platter'), .12));
        }
      }, extra: () => _glide(edge, 36));
      // Off the menu, then back to the shelf.
      await click(Offset(math.max(8.0, r.left - 160), r.center.dy));
      await _delay(900);
      final back = _rectOf(find((e) => e.widget is GlassActionRow && inReader(e)));
      await measure('close document to shelf', () => click(Offset(back.left + back.height / 2, back.center.dy)), settleMs: 1200);
      if (app.activeTabId != null) throw StateError('The reader did not close');
    }
    debugPrint('MOTION_PROFILE completed, $_remounts rebuilt subtrees probed');
  } catch (error, trace) {
    await File(p.join(out.path, 'error.txt')).writeAsString('$error\n$trace', flush: true);
    debugPrint('MOTION_PROFILE failed: $error\n$trace');
    exitCode = 1;
  } finally {
    await File(p.join(out.path, 'motion-profile-$_variant.json'))
        .writeAsString(const JsonEncoder.withIndent('  ').convert(results), flush: true);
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
