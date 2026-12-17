// Visual QA for selection translation: opens a generated PDF in the real
// reader and translates with the real OpenAI client, talking to a stand-in
// service on this machine (127.0.0.1) that streams canned answers. Text is
// selected with simulated mouse events. Settings and the key live in memory
// only. Saves screenshots of the window following the selection, pinned,
// being docked and docked (light and dark), a word looked up by double click,
// the tool dock, and the settings. Nothing here runs in the shipped app.
//
//   flutter run -d windows -t lib/dev/translation_shots.dart --dart-define=SHOTS_OUT=<dir>
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/widgets.dart' as pw;
import 'package:pdfrx/pdfrx.dart';

import '../app.dart';
import '../design/glass.dart';
import '../models/annotation.dart';
import '../models/document_session.dart';
import '../models/preferences.dart';
import '../models/translation.dart';
import '../services/storage_service.dart';
import '../services/translation_service.dart';
import '../state/app_controller.dart';
import '../state/translation_controller.dart';
import '../widgets/reader/reader_chrome.dart';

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

/// Translation settings, layout and key kept in memory, never on disk.
class _MemoryStore extends TranslationStore {
  _MemoryStore(this.settings, this.key);
  TranslationSettings settings;
  TranslationLayout layout = const TranslationLayout();
  String key;
  @override
  Future<(TranslationSettings, TranslationLayout)> load() async => (settings, layout);
  @override
  Future<void> saveSettings(TranslationSettings s) async => settings = s;
  @override
  Future<void> saveLayout(TranslationLayout l) async => layout = l;
  @override
  Future<String?> readKey() async => key;
  @override
  Future<void> writeKey(String k) async => key = k;
}

class _ShotApp extends AppController {
  _ShotApp(Directory dir, TranslationController translation)
    : super(storage: _ShotStorage(dir), translation: translation);
  @override
  bool get initialized => true;
}

/// A local stand-in for the Chat Completions API: streams a fixed answer a
/// few characters at a time.
Future<HttpServer> _standIn(List<String> asked) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final body = await utf8.decoder.bind(request).join();
    final response = request.response;
    if (request.uri.path.endsWith('/models')) {
      response.headers.contentType = ContentType.json;
      response.write(
        jsonEncode({
          'data': [
            {'id': 'gpt-5.4-mini'},
            {'id': 'gpt-6-luna'},
            {'id': 'text-embedding-3-small'},
          ],
        }),
      );
      await response.close();
      return;
    }
    final messages = (jsonDecode(body) as Map)['messages'] as List;
    final text = (messages.last as Map)['content'] as String;
    asked.add(text);
    final reply = text.startsWith('Liquid glass')
        ? '液态玻璃应当像是页面的一部分，而不是贴在上面的贴纸。选中的文字保持清晰锐利、易于阅读，而色调沿用应用中其他所有控件使用的强调色。'
        : !text.contains(' ')
        ? '贴纸；标签\n/ˈstɪkə(r)/ n.\n1. 贴纸，不干胶标签\n2.（口）难对付的问题'
        : text.startsWith('Section')
        ? '第 1.3 节：用于可复现滚动和选择的一行文字。'
        : '（译文）$text';
    response.headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
    response.bufferOutput = false;
    try {
      for (var i = 0; i < reply.length; i += 3) {
        final piece = reply.substring(i, i + 3 > reply.length ? reply.length : i + 3);
        response.write(
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {'content': piece},
              },
            ],
          })}\n\n',
        );
        await response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      response.write('data: [DONE]\n\n');
      await response.close();
    } catch (_) {
      // The reader moved on to another passage.
    }
  });
  return server;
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
    'colour used by every other control in the application.';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize();
  await LiquidGlassEngine.warmUp();
  final work = await Directory.systemTemp.createTemp('lumina-translation-shots-');
  final out = Directory(
    _out.isNotEmpty ? _out : p.join(File(Platform.resolvedExecutable).parent.path, 'translation-shots'),
  );
  await out.create(recursive: true);

  final asked = <String>[];
  final service = await _standIn(asked);
  final translation = TranslationController(
    store: _MemoryStore(
      TranslationSettings(baseUrl: 'http://127.0.0.1:${service.port}/v1', proxyMode: TranslationProxyMode.direct),
      'sk-local-test-0000',
    ),
    translator: OpenAiTranslator(),
  );
  await translation.load();
  await translation.updateSettings(
    (s) => s.copyWith(
      instructions: '${TranslationPreset.academic.text}\n${TranslationPreset.termsWithSource.text}',
      glossary: const [
        GlossaryEntry('liquid glass', '液态玻璃'),
        GlossaryEntry('sticker', '贴纸'),
        GlossaryEntry('accent colour', '强调色'),
      ],
    ),
  );
  final app = _ShotApp(work, translation);
  await app.updatePrefs((prefs) => prefs.copyWith(autoSaveToPdf: false, autoHideHud: false, libraryGrid: false));
  final doc = pw.Document();
  for (var i = 1; i <= 2; i++) {
    doc.addPage(
      pw.Page(
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text('Chapter $i  Reading with Lumina', style: pw.TextStyle(fontSize: 22)),
            pw.SizedBox(height: 14),
            for (var k = 0; k < 3; k++) ...[
              pw.Text(_paragraph, style: const pw.TextStyle(fontSize: 12, lineSpacing: 3)),
              pw.SizedBox(height: 10),
            ],
            for (var row = 1; row <= 6; row++)
              pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 4),
                child: pw.Text('Section $i.$row   A line of text for reproducible scrolling and selection.'),
              ),
          ],
        ),
      ),
    );
  }
  final path = p.join(work.path, 'translation.pdf');
  await File(path).writeAsBytes(await doc.save());
  await app.restoreRecent(
    RecentDocument(path: path, title: '翻译样本', lastOpenedAt: DateTime.utc(2026, 1, 1), pageCount: 2, lastPage: 1),
  );

  final boundary = GlobalKey();
  runApp(
    RepaintBoundary(
      key: boundary,
      child: LuminaApp(app: app),
    ),
  );

  /// The same app in a phone-sized window (compact layout).
  void phone() => runApp(
    Center(
      child: SizedBox(
        width: 400,
        height: 820,
        child: RepaintBoundary(
          key: boundary,
          child: MediaQuery(
            data: MediaQueryData.fromView(WidgetsBinding.instance.platformDispatcher.views.first).copyWith(
              size: const Size(400, 820),
              padding: const EdgeInsets.only(top: 28, bottom: 18),
              viewPadding: const EdgeInsets.only(top: 28, bottom: 18),
            ),
            child: LuminaApp(app: app),
          ),
        ),
      ),
    ),
  );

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
    debugPrint('TRANSLATION_SHOTS saved $name');
  }

  const mouse = 7;
  var pointer = 1200;
  void send(PointerEvent e) => GestureBinding.instance.handlePointerEvent(e);
  var mouseAt = Offset.zero;

  Future<void> mouseMove(Offset to, {bool held = false, int steps = 10}) async {
    final from = mouseAt;
    for (var s = 1; s <= steps; s++) {
      final at = Offset.lerp(from, to, s / steps)!;
      send(
        held
            ? PointerMoveEvent(
                pointer: pointer,
                device: mouse,
                position: at,
                delta: at - mouseAt,
                kind: PointerDeviceKind.mouse,
                buttons: kPrimaryButton,
              )
            : PointerHoverEvent(device: mouse, position: at, delta: at - mouseAt, kind: PointerDeviceKind.mouse),
      );
      mouseAt = at;
      await _delay(16);
    }
  }

  Future<void> mouseDown() async {
    send(
      PointerDownEvent(
        pointer: ++pointer,
        device: mouse,
        position: mouseAt,
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      ),
    );
    await _delay(16);
  }

  Future<void> mouseUp() async {
    send(PointerUpEvent(pointer: pointer, device: mouse, position: mouseAt, kind: PointerDeviceKind.mouse));
    await _delay(16);
  }

  Future<void> click(Offset at) async {
    await mouseMove(at, steps: 4);
    await mouseDown();
    await mouseUp();
  }

  Future<void> waitFor(bool Function() done, String what, {int tries = 80}) async {
    for (var i = 0; i < tries; i++) {
      if (done()) return;
      await _delay(50);
    }
    throw StateError('Timed out waiting for $what');
  }

  try {
    await _delay(1800);
    send(PointerAddedEvent(device: mouse, position: Offset.zero, kind: PointerDeviceKind.mouse));
    final root = boundary.currentContext! as Element;
    Rect rectOf(bool Function(Widget w) test) {
      final e = _elements(root).firstWhere((e) => test(e.widget));
      final box = e.findRenderObject()! as RenderBox;
      return box.localToGlobal(Offset.zero) & box.size;
    }

    Rect keyed(String key) => rectOf((w) => w.key == ValueKey(key));

    await app.openDocument(path);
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
    await _delay(1500);
    final pageText = await pdf.document.pages.first.loadStructuredText();
    final full = pageText.fullText;
    Offset charAt(int index) => pdf.documentToGlobal(
      pageText.charRects[index]
          .toRectInDocument(page: pdf.document.pages.first, pageRect: pdf.layout.pageLayouts.first)
          .center,
    )!;

    Future<void> selectByMouse(int from, int to) async {
      await mouseMove(charAt(from), steps: 6);
      await mouseDown();
      await mouseMove(charAt(to), held: true, steps: 14);
      await mouseUp();
    }

    bool done() => translation.job.value.phase == TranslationPhase.done;

    // 1. A passage selected with the mouse: the window opens below it and
    // the translation streams in.
    final start = full.indexOf('Liquid glass should');
    final end = full.indexOf('placed on top of it.') + 'placed on top of it.'.length - 1;
    await selectByMouse(start, end);
    await waitFor(() => translation.job.value.phase == TranslationPhase.streaming, 'the translation to stream');
    await _delay(500);
    await snapshot('01-follow-streaming');
    await waitFor(done, 'the passage');
    await _delay(400);
    await snapshot('02-follow-done');
    debugPrint('TRANSLATION_SHOTS asked "${asked.last}" -> "${translation.job.value.result}"');

    // 2. Pinned: it stays where it is and translates the next selection.
    await click(keyed('translation-pin').center);
    await _delay(500);
    final row = full.indexOf('Section 1.3');
    await click(charAt(row - 30));
    await _delay(500);
    await selectByMouse(row, full.indexOf('selection.', row) + 'selection.'.length - 1);
    await waitFor(() => done() && translation.job.value.source.startsWith('Section'), 'the pinned translation');
    await _delay(400);
    await snapshot('03-pinned-next');

    // 3. Dragged into the right edge: the dock is previewed, then the page
    // makes room for it.
    final header = keyed('translation-header');
    final size = (root.findRenderObject()! as RenderBox).size;
    await mouseMove(header.centerLeft + const Offset(70, 0), steps: 4);
    await mouseDown();
    await mouseMove(Offset(size.width - 120, header.center.dy + 60), held: true, steps: 12);
    await mouseMove(Offset(size.width - 40, header.center.dy + 80), held: true, steps: 6);
    await _delay(250);
    await snapshot('04-dock-preview');
    await mouseUp();
    await _delay(900);
    await snapshot('05-docked-right');
    if (translation.layout.value.dock != TranslationDock.right) throw StateError('The window did not dock');

    // 4. A word, by double click: answered like a dictionary entry.
    final word = full.indexOf('sticker') + 2;
    await click(charAt(word));
    await _delay(80);
    await click(charAt(word));
    await waitFor(() => done() && translation.job.value.source == 'sticker', 'the word');
    await _delay(400);
    await snapshot('06-word');
    await app.updatePrefs((prefs) => prefs.copyWith(themeMode: ThemeMode.dark));
    await _delay(900);
    await snapshot('07-docked-dark');
    await app.updatePrefs((prefs) => prefs.copyWith(themeMode: ThemeMode.light));
    await _delay(700);

    // 5. The annotation tools, out of the way of the docked window.
    final top = _elements(root).map((e) => e.widget).whereType<ReaderTopBar>().first;
    top.controller.pickTool(AnnotationTool.pen);
    await _delay(800);
    await snapshot('08-tool-dock');
    top.controller.setToolsOpen(false);
    translation.hide();
    await _delay(600);

    // 6. Settings: the translation section and its setup dialog.
    app.leaveReader();
    app.showPage(ShellPage.settings);
    await _delay(1200);
    final serviceRow = _elements(root).firstWhere((e) => e.widget.key == const ValueKey('translation-service-row'));
    await Scrollable.ensureVisible(serviceRow, alignment: .3);
    await _delay(700);
    await snapshot('09-settings');
    await click(keyed('translation-service-row').center);
    await _delay(900);
    await snapshot('10-setup');
    Navigator.of(serviceRow, rootNavigator: true).pop();
    await _delay(600);
    await click(keyed('translation-glossary-row').center);
    await _delay(900);
    await snapshot('11-glossary');
    Navigator.of(serviceRow, rootNavigator: true).pop();
    await _delay(600);
    await click(keyed('translation-requirements-row').center);
    await _delay(900);
    await snapshot('12-requirements');
    Navigator.of(serviceRow, rootNavigator: true).pop();
    await _delay(600);

    // 7. A phone: the window follows the selection across the narrow page,
    // and docks along the bottom.
    translation.updateLayout((l) => const TranslationLayout());
    phone();
    await _delay(1500);
    await app.openDocument(path);
    PdfViewerController? small;
    final phoneRoot = boundary.currentContext! as Element;
    for (var i = 0; i < 120 && small == null; i++) {
      await _delay(100);
      for (final e in _elements(phoneRoot)) {
        final w = e.widget;
        if (w is PdfViewer && w.controller?.isReady == true) small = w.controller;
      }
    }
    if (small == null) throw StateError('The phone reader did not become ready');
    final narrow = small;
    await _delay(1200);
    Offset phoneChar(int index) => narrow.documentToGlobal(
      pageText.charRects[index]
          .toRectInDocument(page: narrow.document.pages.first, pageRect: narrow.layout.pageLayouts.first)
          .center,
    )!;
    final second = full.indexOf('words keep their ink');
    await mouseMove(phoneChar(second), steps: 6);
    await mouseDown();
    await mouseMove(phoneChar(full.indexOf('legible', second) + 6), held: true, steps: 14);
    await mouseUp();
    await waitFor(() => done() && translation.job.value.source.startsWith('words'), 'the phone translation');
    await _delay(500);
    await snapshot('13-phone-follow');
    Rect phoneKeyed(String key) {
      final e = _elements(phoneRoot).firstWhere((e) => e.widget.key == ValueKey(key));
      final box = e.findRenderObject()! as RenderBox;
      return box.localToGlobal(Offset.zero) & box.size;
    }

    final grip = phoneKeyed('translation-header');
    final frame = (phoneRoot.findRenderObject()! as RenderBox).localToGlobal(Offset.zero);
    await mouseMove(grip.centerLeft + const Offset(60, 0), steps: 4);
    await mouseDown();
    await mouseMove(Offset(frame.dx + 200, frame.dy + 790), held: true, steps: 14);
    await _delay(250);
    await snapshot('14-phone-dock-preview');
    await mouseUp();
    await _delay(900);
    await snapshot('15-phone-docked');
    if (translation.layout.value.dock != TranslationDock.bottom) throw StateError('The phone window did not dock');
    debugPrint('TRANSLATION_SHOTS completed (${asked.length} requests)');
  } catch (error, trace) {
    await File(p.join(out.path, 'error.txt')).writeAsString('$error\n$trace', flush: true);
    debugPrint('TRANSLATION_SHOTS failed: $error\n$trace');
    exitCode = 1;
  } finally {
    final renderPaths = app.openTabs.map((tab) => tab.renderPath).whereType<String>().toList();
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    for (final path in renderPaths) {
      await app.files.discardRenderCopy(path);
    }
    app.dispose();
    await service.close(force: true);
    try {
      await work.delete(recursive: true);
    } catch (_) {}
  }
  exit(exitCode);
}
