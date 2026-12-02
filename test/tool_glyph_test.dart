import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/widgets/reader/tool_glyph.dart';

void main() {
  testWidgets('pen, marker and eraser fill progressively across the selection midpoint', (tester) async {
    const key = ValueKey('tool art');
    for (final tool in [ToolGroup.ink, ToolGroup.markup, ToolGroup.eraser]) {
      final weights = <int>[];
      for (final progress in [0.0, 0.49, 0.51, 1.0]) {
        await tester.pumpWidget(
          Center(
            child: RepaintBoundary(
              key: key,
              child: ColoredBox(
                color: Colors.white,
                child: ToolGlyph(group: tool, emphasis: progress, color: Colors.black),
              ),
            ),
          ),
        );
        final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
        final weight = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 4);
          try {
            final pixels = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
            var darkness = 0;
            for (var i = 0; i < pixels.lengthInBytes; i += 4) {
              darkness += 255 - pixels.getUint8(i);
            }
            return darkness;
          } finally {
            image.dispose();
          }
        });
        weights.add(weight!);
      }
      expect(weights[1], greaterThan(weights[0]), reason: tool.name);
      expect(weights[2], greaterThan(weights[1]), reason: tool.name);
      expect(weights[3], greaterThan(weights[2]), reason: tool.name);
      expect((weights[2] - weights[1]) / (weights[3] - weights[0]), lessThan(0.12), reason: tool.name);
    }
  });
}
