import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/widgets/reader/text_actions.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('all four text actions fit a narrow pane with large text', (t) async {
    TextAction? action;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: 184, child: TextSelectionActions(onAction: (a, _) => action = a)),
            ),
          ),
        ),
      ),
    );
    for (final a in TextAction.values) {
      final hit = find.byTooltip(a.label);
      expect(hit, findsOneWidget);
      expect(t.getRect(hit).right, lessThanOrEqualTo(184));
      await t.tap(hit);
      expect(action, a);
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('preview shows the note and quote and exposes edit, color and dismissal', (t) async {
    var edits = 0, closes = 0;
    Color? color;
    final mark = TextMarkupAnnotation(
      id: 'mark',
      pageNumber: 3,
      createdAt: DateTime(2026),
      colorValue: 0xffffd43b,
      opacity: .5,
      author: 'Test',
      markupKind: TextMarkupKind.highlight,
      rects: const [NormRect(.1, .25, .5, .27)],
      quotedText: 'Quoted text',
      comment: 'Review the sample.',
    );
    const safe = Rect.fromLTWH(36, 60, 202, 244);
    const anchor = Rect.fromLTWH(180, 274, 40, 15);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomSingleChildLayout(
            delegate: const AnnotationPopupLayout(anchor, safe, 310),
            child: AnnotationPreview(
              annotation: mark,
              onClose: () => closes++,
              onEdit: () => edits++,
              onColor: (c) => color = c,
              onCopy: (_) {},
              onDelete: () {},
            ),
          ),
        ),
      ),
    );
    expect(find.text('Review the sample.'), findsOneWidget);
    expect(find.text('Quoted text'), findsOneWidget);
    final bubble = t.getRect(find.byType(AnnotationPreview));
    expect(bubble.top, greaterThanOrEqualTo(safe.top));
    expect(bubble.bottom, lessThan(anchor.top));
    expect(bubble.right, lessThanOrEqualTo(safe.right));
    await t.tap(find.text('编辑'));
    expect(edits, 1);
    await t.tap(find.byIcon(Icons.more_horiz_rounded));
    await t.pumpAndSettle();
    await t.tap(find.text('标记颜色'));
    await t.pumpAndSettle();
    await t.tap(find.text('绿色'));
    await t.pumpAndSettle();
    expect(color, AnnotationColors.swatches[1]);
    await t.tap(find.byTooltip('关闭预览'));
    expect(closes, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets('selecting via long press on highlighter applies the released color', (t) async {
    final applied = <(TextAction, Color)>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(width: 270, child: TextSelectionActions(onAction: (a, c) => applied.add((a, c)))),
          ),
        ),
      ),
    );
    // Wide enough for labels, so the label (not a tooltip) names the action.
    expect(find.byTooltip('高亮'), findsNothing);
    final f = await t.startGesture(t.getCenter(find.text('高亮')));
    // Frame by frame, as on a device: the press lifts the lens straight away,
    // and the hold must survive that rebuild to reach the colours.
    for (var i = 0; i < 40; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.pumpAndSettle();
    expect(find.byType(ModalBarrier), findsWidgets);
    final target = t.getCenter(find.text('粉色'));
    await f.moveTo(target);
    await f.up();
    await t.pumpAndSettle();
    expect(applied, [(TextAction.highlight, AnnotationColors.swatches[3])]);
  });
}
