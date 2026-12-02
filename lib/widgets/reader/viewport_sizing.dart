import 'dart:ui';

import 'package:pdfrx/pdfrx.dart';

/// Keep the existing initial zoom and paged-layout behavior. On a width
/// change in continuous reading, pdfrx can keep fitted pages within the new
/// pane while preserving a manually zoomed-in reading point.
class ReaderViewportSizing extends PdfViewerSizeDelegateProvider {
  const ReaderViewportSizing();

  @override
  PdfViewerSizeDelegate create() => _ReadingSizeDelegate();

  @override
  bool operator ==(Object other) => other is ReaderViewportSizing;
  @override
  int get hashCode => runtimeType.hashCode;
}

class _ReadingSizeDelegate extends PdfViewerSizeDelegateLegacy {
  static const _base = PdfViewerSizeDelegateProviderLegacy();
  final _resizing = const PdfViewerSizeDelegateProviderSmart(smartMaxScale: 8).create();

  _ReadingSizeDelegate()
    : super(
        maxScale: _base.maxScale,
        minScale: _base.minScale,
        useAlternativeFitScaleAsMinScale: _base.useAlternativeFitScaleAsMinScale,
        onePassRenderingScaleThreshold: _base.onePassRenderingScaleThreshold,
        calculateInitialZoom: _base.calculateInitialZoom,
      );

  @override
  void init(PdfViewerController controller) {
    super.init(controller);
    _resizing.init(controller);
  }

  @override
  void dispose() {
    _resizing.dispose();
    super.dispose();
  }

  @override
  void onLayoutUpdate({
    required PdfViewerLayoutSnapshot oldState,
    required PdfViewerLayoutSnapshot newState,
    required double currentZoom,
    required Rect oldVisibleRect,
    required int? anchorPageNumber,
    required bool isLayoutChanged,
    required bool isViewSizeChanged,
  }) {
    if (isViewSizeChanged &&
        oldState.viewSize.width != newState.viewSize.width &&
        oldState.layout?.fitMode == PdfFitMode.none &&
        newState.layout?.fitMode == PdfFitMode.none &&
        oldState.layout?.documentSize == newState.layout?.documentSize) {
      _resizing.onLayoutUpdate(
        oldState: oldState,
        newState: newState,
        currentZoom: currentZoom,
        oldVisibleRect: oldVisibleRect,
        anchorPageNumber: anchorPageNumber,
        isLayoutChanged: false,
        isViewSizeChanged: true,
      );
    } else {
      super.onLayoutUpdate(
        oldState: oldState,
        newState: newState,
        currentZoom: currentZoom,
        oldVisibleRect: oldVisibleRect,
        anchorPageNumber: anchorPageNumber,
        isLayoutChanged: isLayoutChanged,
        isViewSizeChanged: isViewSizeChanged,
      );
    }
  }
}
