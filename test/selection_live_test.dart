import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/widgets/reader/liquid_text_selection.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// pdfrx reports a selection change through `onTextSelectionChange` only
/// once it has stood still for this long; the outline must not wait for it.
const _reportDelay = Duration(milliseconds: 300);
const _frame = Duration(milliseconds: 16);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => pdfrxInitialize());

  testWidgets('a mouse drag shows what it selects while the button is held', (tester) async {
    final v = await _mount(tester);
    final line = v.text.fullText.indexOf('line 1 ');
    // The "e" of "line" two lines further down, and the line after that.
    final third = v.text.fullText.indexOf('Page 1 line 3') + 10;
    final fourth = v.text.fullText.indexOf('Page 1 line 4');
    expect(line, greaterThanOrEqualTo(0));
    expect(v.text.fullText[third], 'e');
    expect(fourth, greaterThan(third));

    final mouse = await tester.startGesture(v.global(line), kind: PointerDeviceKind.mouse);
    Future<void> moveTo(int index) async {
      await mouse.moveTo(v.global(index));
      for (var i = 0; i < 4; i++) {
        await tester.pump(_frame);
      }
    }

    // Along the first line: the outline ends on the character under the mouse.
    for (final i in [line + 3, line + 8, line + 12]) {
      await moveTo(i);
    }
    expect(v.reports(), 0, reason: 'pdfrx has not reported the selection yet');
    var outline = _outline(tester);
    expect(outline, isNotNull, reason: 'nothing drawn while the mouse is still moving');
    expect(outline!.opacity, greaterThan(.5));
    expect(outline.bounds.left, closeTo(v.local(line).left, 2));
    expect(outline.bounds.right, closeTo(v.local(line + 12).right, 2));
    expect(outline.bounds.bottom, lessThan(v.local(third).top), reason: 'a single line so far');

    // Down two lines: the outline grows with it, frame by frame.
    await moveTo(third);
    outline = _outline(tester)!;
    expect(outline.bounds.contains(v.local(third).center), isTrue);
    expect(outline.bounds.bottom, lessThan(v.local(fourth).top));
    expect(v.reports(), 0, reason: 'still moving: pdfrx keeps postponing its report');

    await mouse.up();
    await tester.pump(_reportDelay * 2);
    expect(v.reports(), 1);
    expect(_outline(tester), isNotNull, reason: 'the selection stays after release');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a selection set or cleared shows at once, without waiting for its report', (tester) async {
    final v = await _mount(tester);
    final start = v.text.fullText.indexOf('selection');
    await v.controller.textSelectionDelegate.setTextSelectionPointRange(
      PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(v.text, start), PdfTextSelectionPoint(v.text, start + 8)),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(_frame);
    }
    expect(v.reports(), 0);
    final outline = _outline(tester);
    expect(outline, isNotNull);
    expect(outline!.bounds.right, closeTo(v.local(start + 8).right, 2));

    await v.controller.textSelectionDelegate.clearTextSelection();
    for (var i = 0; i < 16; i++) {
      await tester.pump(_frame);
    }
    expect(_outline(tester), isNull, reason: 'it fades out on its own');
    await tester.pump(_reportDelay);
    await tester.pumpWidget(const SizedBox());
  });
}

typedef _Viewer = ({
  PdfViewerController controller,
  PdfPageText text,
  Offset Function(int index) global,
  Rect Function(int index) local,

  /// How often pdfrx has reported a changed selection.
  int Function() reports,
});

/// The selection outline as drawn: its bounds in the viewer and its opacity.
({Rect bounds, double opacity})? _outline(WidgetTester tester) {
  final painters = tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .map((p) => p.painter)
      .where((p) => p.runtimeType.toString() == '_SelectionPainter')
      .toList();
  if (painters.isEmpty) return null;
  expect(painters, hasLength(1));
  final painter = painters.single as dynamic;
  final contours = (painter.contours as List).cast<ContinuousSelectionContour>();
  if (contours.isEmpty) return null;
  return (bounds: contours.map((c) => c.bounds).reduce((a, b) => a.expandToInclude(b)), opacity: painter.opacity as double);
}

Future<_Viewer> _mount(WidgetTester tester) async {
  final document = (await tester.runAsync(() => PdfDocument.openData(_pdf(), useProgressiveLoading: false)))!;
  addTearDown(document.dispose);
  final controller = PdfViewerController();
  // Wired as in the reader: a pointer held on the page makes the outline
  // keep up with every change instead of flowing between them.
  final touched = ValueNotifier(false);
  addTearDown(touched.dispose);
  var ready = false, reports = 0;
  await tester.pumpWidget(
    MaterialApp(
      // As in the reader: pdfrx's own flat selection is hidden.
      theme: ThemeData(textSelectionTheme: const TextSelectionThemeData(selectionColor: Colors.transparent)),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 500,
            height: 400,
            child: Listener(
              onPointerDown: (_) => touched.value = true,
              onPointerUp: (_) => touched.value = false,
              onPointerCancel: (_) => touched.value = false,
              child: PdfViewer(
                PdfDocumentRefDirect(document, autoDispose: false),
                controller: controller,
                params: PdfViewerParams(
                  onViewerReady: (_, _) => ready = true,
                  textSelectionParams: PdfTextSelectionParams(showContextMenuAutomatically: false, onTextSelectionChange: (_) => reports++),
                  viewerOverlayBuilder: (context, size, _) => [
                    Positioned.fill(
                      child: LiquidTextSelectionOverlay(viewer: controller, viewportSize: size, darkPage: false, tracking: touched),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 100 && !ready; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  expect(ready, isTrue);
  // The viewer hit-tests a selection with the text in this shared cache.
  final text = (await tester.runAsync(() => PdfPageTextCache.forDocument(document).load(document.pages.first)))!;
  await tester.pump(_reportDelay);
  reports = 0;

  Rect doc(int index) => text.charRects[index].toRectInDocument(page: document.pages.first, pageRect: controller.layout.pageLayouts.first);
  return (
    controller: controller,
    text: text,
    global: (index) => controller.documentToGlobal(doc(index).center)!,
    local: (index) {
      final r = doc(index);
      return Rect.fromPoints(controller.documentToLocal(r.topLeft), controller.documentToLocal(r.bottomRight));
    },
    reports: () => reports,
  );
}

/// Three pages of monospaced lines, 30 points apart.
Uint8List _pdf({int pages = 3, int lines = 12}) {
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [${List.generate(pages, (i) => '${4 + i * 2} 0 R').join(' ')}] /Count $pages >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>',
  ];
  for (var page = 1; page <= pages; page++) {
    final content = StringBuffer('BT /F1 14 Tf 30 TL 40 540 Td ');
    for (var line = 1; line <= lines; line++) {
      content.write('(Page $page line $line of the selection sample) Tj T* ');
    }
    content.write('ET');
    objects
      ..add(
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 420 600] '
        '/Resources << /Font << /F1 3 0 R >> >> /Contents ${objects.length + 2} 0 R >>',
      )
      ..add('<< /Length ${content.length} >>\nstream\n$content\nendstream');
  }
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    out.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF');
  return Uint8List.fromList(ascii.encode(out.toString()));
}
