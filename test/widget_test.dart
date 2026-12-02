import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/design/colors.dart';
import 'package:lumina_pdf/design/glass.dart';
import 'package:lumina_pdf/design/theme.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/painting/annotation_painter.dart';
import 'package:lumina_pdf/screens/shell.dart';
import 'package:lumina_pdf/services/markdown_export.dart';
import 'package:lumina_pdf/state/app_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final now = DateTime.utc(2026, 12, 1, 8);

  test('annotation bundle JSON round-trip keeps every type and new fields', () {
    final original = DocumentAnnotationBundle(
      lastPage: 3,
      updatedAt: now,
      embeddedHash: 'abc',
      pdfDirty: true,
      layoutMode: 'dualSpread',
      bookmarks: [DocumentBookmark(id: 'bm', pageNumber: 2, title: '方法', createdAt: now)],
      annotations: [
        TextMarkupAnnotation(
          id: 'mk',
          pageNumber: 1,
          colorValue: 0xFFFFD43B,
          opacity: 0.44,
          createdAt: now,
          markupKind: TextMarkupKind.highlight,
          rects: const [NormRect(0.1, 0.2, 0.8, 0.24)],
          quotedText: 'Material 3',
          comment: '重点',
        ),
        InkAnnotation(
          id: 'ink',
          pageNumber: 3,
          colorValue: 0xFF2563EB,
          opacity: 1,
          createdAt: now,
          points: const [NormPoint(0.2, 0.3, pressure: 0.5), NormPoint(0.4, 0.5)],
          strokeWidth: 3,
        ),
        ShapeAnnotation(
          id: 'sh',
          pageNumber: 3,
          colorValue: 0xFFEF4444,
          opacity: 0.9,
          createdAt: now,
          shapeKind: AnnotationShapeKind.arrow,
          start: const NormPoint(0.1, 0.1),
          end: const NormPoint(0.6, 0.6),
          strokeWidth: 2.5,
        ),
        StickyNoteAnnotation(
          id: 'sn',
          pageNumber: 2,
          colorValue: 0xFFFFD43B,
          opacity: 1,
          createdAt: now,
          position: const NormPoint(0.5, 0.5),
          content: '核对数据',
        ),
        TextBoxAnnotation(
          id: 'tb',
          pageNumber: 4,
          colorValue: 0xFF1E293B,
          opacity: 1,
          createdAt: now,
          position: const NormPoint(0.3, 0.4),
          text: '已审阅',
        ),
      ],
    );
    final restored = DocumentAnnotationBundle.fromJson(original.toJson());
    expect(restored.annotations.length, 5);
    expect(restored.embeddedHash, 'abc');
    expect(restored.pdfDirty, isTrue);
    expect(restored.layoutMode, 'dualSpread');
    expect((restored.annotations[0] as TextMarkupAnnotation).comment, '重点');
    expect((restored.annotations[1] as InkAnnotation).hasPressure, isTrue);
    expect(restored.annotations[3], isA<StickyNoteAnnotation>());
  });

  test('legacy "note" field is read as the comment', () {
    final a = PdfAnnotation.fromJson({
      'kind': 'textMarkup',
      'id': 'x',
      'pageNumber': 1,
      'colorValue': 0xFFFFD43B,
      'opacity': 0.4,
      'createdAt': now.toIso8601String(),
      'markupKind': 'highlight',
      'rects': const [],
      'note': '旧版批注',
    });
    expect(a.comment, '旧版批注');
  });

  test('eraser hit-testing finds an ink stroke and misses empty space', () {
    final ink = InkAnnotation(
      id: 'ink',
      pageNumber: 1,
      colorValue: 0xFF2563EB,
      opacity: 1,
      createdAt: now,
      points: const [NormPoint(0.1, 0.5), NormPoint(0.9, 0.5)],
      strokeWidth: 3,
    );
    const size = Size(600, 800);
    expect(hitTestPageAnnotation([ink], const Offset(300, 405), size)?.id, 'ink');
    expect(hitTestPageAnnotation([ink], const Offset(300, 120), size), isNull);
  });

  test('Markdown digest lists page, quote, comment and bookmarks', () async {
    final md = await MarkdownExporter.build(
      title: '论文',
      fileName: 'paper.pdf',
      pageCount: 5,
      annotations: [
        TextMarkupAnnotation(
          id: 'a',
          pageNumber: 2,
          colorValue: 0xFFFFD43B,
          opacity: 0.4,
          createdAt: now,
          markupKind: TextMarkupKind.highlight,
          rects: const [NormRect(0.1, 0.1, 0.5, 0.12)],
          quotedText: 'the powerhouse of the cell',
          comment: '记住这句',
        ),
      ],
      bookmarks: [DocumentBookmark(id: 'b', pageNumber: 4, title: '结论', createdAt: now)],
      textOf: (_) async => null,
      now: now,
    );
    expect(md, contains('title: "论文"'));
    expect(md, contains('## 第 2 页'));
    expect(md, contains('==the powerhouse of the cell=='));
    expect(md, contains('**批注**：记住这句'));
    expect(md, contains('## 书签'));
  });

  test('seeded scheme keeps the seed as primary and surfaces near gray', () {
    final light = seededColorScheme(seed: const Color(0xFF007AFF), brightness: Brightness.light);
    final dark = seededColorScheme(seed: const Color(0xFF007AFF), brightness: Brightness.dark, pureBlack: true);
    expect(light.primary.b, greaterThan(light.primary.r));
    expect(dark.surface, Colors.black);
    final colors = LuminaColors.from(light);
    expect(colors.card.computeLuminance(), greaterThan(colors.page.computeLuminance()));
  });

  testWidgets('Liquid glass renders with and without glass enabled', (tester) async {
    for (final enabled in [true, false]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLuminaTheme(seed: const Color(0xFF007AFF), brightness: Brightness.light),
          home: Builder(
            builder: (context) => GlassTheme(
              data: GlassThemeData.fromScheme(Theme.of(context).colorScheme, opaqueColor: Colors.white, enabled: enabled),
              child: const Scaffold(
                body: Center(child: LiquidGlass(padding: EdgeInsets.all(16), child: Text('Lumina'))),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Lumina'), findsOneWidget);
    }
  });

  testWidgets('Shell lays out the library on desktop and phone widths', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final app = AppController();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1.0;

    for (final size in const [Size(1380, 880), Size(412, 915)]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLuminaTheme(seed: const Color(0xFF007AFF), brightness: Brightness.light),
          home: AppShell(app: app),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('书架'), findsWidgets);
      expect(find.text('全部文档'), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
