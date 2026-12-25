part of 'glass.dart';

/// Samples the application's own painted content before each pane. At a given
/// depth the samples occupy separate rectangles of one GPU-resident image.
class GlassCaptureHost extends SingleChildRenderObjectWidget {
  const GlassCaptureHost({super.key, this.enabled = true, required super.child});

  /// Off, it only passes its child through. It stays in the tree either way:
  /// adding or removing it would rebuild everything below it from scratch.
  final bool enabled;

  @visibleForTesting
  static int captures = 0;

  @visibleForTesting
  static int liveCaptureImages = 0;

  @visibleForTesting
  static int reusedTiles = 0;
  static const _profile = bool.fromEnvironment('LG_PROFILE');
  static int sampledPixels = 0;
  static int composedFrames = 0;

  @override
  Widget? get child => _CaptureDescendants(enabled: enabled, child: super.child);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _GlassHostBox(MediaQuery.devicePixelRatioOf(context), enabled && !_CaptureScope.activeOf(context));

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _GlassHostBox)
      ..ratio = MediaQuery.devicePixelRatioOf(context)
      ..enabled = enabled && !_CaptureScope.activeOf(context);
  }
}

class _CaptureDescendants extends StatelessWidget {
  const _CaptureDescendants({required this.enabled, required this.child});
  final bool enabled;
  final Widget? child;

  @override
  Widget build(BuildContext context) => _CaptureScope(
    active: enabled || _CaptureScope.activeOf(context),
    child: child ?? const SizedBox.shrink(),
  );
}

class _CaptureScope extends InheritedWidget {
  const _CaptureScope({required this.active, required super.child});
  final bool active;

  static bool activeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_CaptureScope>()?.active ?? false;

  @override
  bool updateShouldNotify(_CaptureScope oldWidget) => active != oldWidget.active;
}

class _GlassHostBox extends RenderProxyBox {
  _GlassHostBox(this._ratio, this._enabled);
  double _ratio;
  bool _enabled;
  final _handle = LayerHandle<_GlassHostLayer>();

  set ratio(double value) {
    if (_ratio == value) return;
    _ratio = value;
    markNeedsPaint();
  }

  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    if (!value) _handle.layer = null;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _enabled;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_enabled) {
      super.paint(context, offset);
      return;
    }
    final host = _handle.layer ??= _GlassHostLayer();
    host.viewport = offset & size;
    host.ratio = _ratio;
    context.pushLayer(host, super.paint, offset);
  }

  @override
  void dispose() {
    _handle.layer = null;
    super.dispose();
  }
}

class _GlassHostLayer extends ContainerLayer {
  Rect viewport = Rect.zero;
  double ratio = 1;
  final _pages = <_CapturePage>[];
  var _panes = <_GlassPaneLayer>{};

  @override
  bool get alwaysNeedsAddToScene => true;

  @override
  void addToScene(ui.SceneBuilder builder) {
    if (GlassCaptureHost._profile) GlassCaptureHost.composedFrames++;
    final scan = _GlassScan(viewport, ratio);
    final root = scan.read(this, Matrix4.identity(), viewport);
    for (final stale in _panes.difference(scan.activePanes)) {
      stale.clearSample();
    }
    _panes = scan.activePanes;
    var page = 0;
    void render(List<_GlassSlot> slots) {
      if (slots.isEmpty) return;
      if (page == _pages.length) _pages.add(_CapturePage());
      _pages[page++].update(root, slots);
    }

    for (final level in scan.levels) {
      var batch = <_GlassSlot>[];
      var height = 0;
      for (final slot in level) {
        if (height + slot.height > 2048) {
          render(batch);
          batch = [];
          height = 0;
        }
        batch.add(slot);
        height += slot.height;
      }
      render(batch);
    }
    while (_pages.length > page) {
      _pages.removeLast().dispose();
    }
    addChildrenToScene(builder);
  }

  @override
  void dispose() {
    for (final pane in _panes) {
      pane.clearSample();
    }
    _panes = {};
    for (final page in _pages) {
      page.dispose();
    }
    _pages.clear();
    super.dispose();
  }
}

/// One retained layer encloses the entire pane. This cuts the background before
/// the pane's own shadow, highlights, and child, including on a fading route.
class _GlassPaneLayer extends ContainerLayer {
  late _RenderLiquidGlass surface;
  Offset offset = Offset.zero;
  ui.Picture? sample;
  List<Object?>? _style;
  Rect? previousRegion;
  bool available = false;
  Rect visibleBounds = Rect.zero;

  @override
  bool get alwaysNeedsAddToScene => true;

  void useSample(_GlassSlot slot, ui.Image image) {
    final style = <Object?>[
      image,
      slot.region,
      slot.origin,
      slot.scale,
      ...slot.toHost.storage,
      offset,
      surface._config.radius,
      surface._config.superellipse,
      surface._config.pull,
      surface._config.refraction,
      surface._config.lens,
      surface._config.saturation,
      surface._config.magnify,
      surface._config.lensBrightness,
      surface._config.legibility,
      surface._goo,
      surface._customPath,
      surface._customBounds,
      if (surface._customPills != null) ...surface._customPills!,
      if (surface._customBlends != null) ...surface._customBlends!,
      surface.size,
    ];
    available = true;
    if (listEquals(_style, style)) return;
    final next = surface._drawSample(slot, image);
    sample?.dispose();
    sample = next;
    _style = style;
  }

  void clearSample() {
    available = false;
    _style = null;
    sample?.dispose();
    sample = null;
  }

  @override
  void addToScene(ui.SceneBuilder builder) {
    if (available && sample != null) {
      builder.addPicture(offset, sample!);
    } else {
      surface._addNativeFrost(builder, offset);
    }
    addChildrenToScene(builder);
  }

  @override
  void dispose() {
    clearSample();
    super.dispose();
  }
}

class _GlassSlot {
  _GlassSlot(this.pane, this.index, this.toHost, this.region, this.scale, this.sigma);
  final _GlassPaneLayer pane;
  final int index;
  final Matrix4 toHost;
  Rect region;
  final double scale, sigma;
  Offset origin = Offset.zero;

  int get width => math.max(1, (region.width * scale).ceil());
  int get height => math.max(1, (region.height * scale).ceil());
}

/// Read the public layer tree once, in paint order. A later pane needs another
/// level only if its sample includes glass painted earlier.
class _GlassScan {
  _GlassScan(this.viewport, this.dpr);
  final Rect viewport;
  final double dpr;
  final levels = <List<_GlassSlot>>[];
  final activePanes = <_GlassPaneLayer>{};
  final _earlier = <(Rect, int)>[];
  int _next = 0;

  _ScenePart read(Layer layer, Matrix4 parentMatrix, Rect clip, {bool supported = true}) {
    final index = _next++;
    final offset = switch (layer) {
      OffsetLayer l => l.offset,
      LeaderLayer l => l.offset,
      _ => Offset.zero,
    };
    final transform = layer is TransformLayer ? layer.transform : null;
    final matrix = offset == Offset.zero && transform == null ? parentMatrix : parentMatrix.clone();
    if (offset != Offset.zero) matrix.translateByDouble(offset.dx, offset.dy, 0, 1);
    if (transform != null) matrix.multiply(transform);
    if (layer is TextureLayer) clip = clip.intersect(MatrixUtils.transformRect(matrix, layer.rect));
    if (layer is PlatformViewLayer) clip = clip.intersect(MatrixUtils.transformRect(matrix, layer.rect));
    final localClip = layer.describeClipBounds();
    if (localClip != null) clip = clip.intersect(MatrixUtils.transformRect(matrix, localClip));
    if (layer is OpacityLayer && layer.alpha == 0) clip = Rect.zero;
    if (layer is _GlassPaneLayer) {
      final s = layer.surface;
      final local = matrix.clone()..translateByDouble(layer.offset.dx, layer.offset.dy, 0, 1);
      final glassBounds = MatrixUtils.transformRect(local, s._shapeBounds);
      layer.visibleBounds = glassBounds.intersect(clip);
      // Limit the sampling to 2D affine transforms. Perspective, platform
      // views and external textures use the compositor's live frost instead.
      final m = local.storage;
      final affine = m[3] == 0 && m[7] == 0 && m[15] == 1 && m.every((x) => x.isFinite);
      if (supported && affine && !clip.isEmpty && glassBounds.overlaps(clip)) {
        final sizeScale = math.max(math.sqrt(m[0] * m[0] + m[1] * m[1]), math.sqrt(m[4] * m[4] + m[5] * m[5]));
        final sigma = s._config.sigma * sizeScale;
        final visible = glassBounds.intersect(clip);
        // The resting bevel samples inward. Only raised lenses need extra
        // pixels outside the outline for displacement.
        final guard = 3 * sigma + 2 + math.max(0.0, -s._config.lens) * 10 * sizeScale;
        final needed = visible.inflate(guard).intersect(viewport);
        // Allocate a stable travel envelope, so small movements and growing
        // menus can continue reading the same image without recapturing.
        final envelope = MatrixUtils.transformRect(
          local,
          s._sampleEnvelope,
        ).inflate(guard + 10 * sizeScale).intersect(viewport);
        final old = layer.previousRegion;
        final region =
            old != null &&
                old.intersect(viewport) == old &&
                old.intersect(needed) == needed &&
                old.width * old.height <= math.max(32.0 * 32.0, envelope.width * envelope.height * 4)
            ? old
            : Rect.fromLTRB(
                (envelope.left / 32).floor() * 32.0,
                (envelope.top / 32).floor() * 32.0,
                (envelope.right / 32).ceil() * 32.0,
                (envelope.bottom / 32).ceil() * 32.0,
              ).intersect(viewport);
        if (!region.isEmpty) {
          layer.previousRegion = region;
          var depth = 0;
          final planeBounds = s._captureBounds == null
              ? visible
              : MatrixUtils.transformRect(local, s._captureBounds!).intersect(clip);
          for (final (bounds, level) in _earlier) {
            if (bounds.overlaps(planeBounds)) depth = math.max(depth, level + 1);
          }
          while (levels.length <= depth) {
            levels.add([]);
          }
          // A frosted sample may be downsampled before applying the blur.
          // Keep three source pixels per blur sigma. Sharp selection lenses
          // retain device resolution, even over a heavily frosted bar.
          final density = sigma > 0 ? (3.0 / sigma).clamp(0.2, 2.0) : 2.0;
          final scale = math.min(math.min(dpr, density), 1536 / region.longestSide);
          levels[depth].add(_GlassSlot(layer, index, local, region, scale, sigma));
          activePanes.add(layer);
          _earlier.add((visible, depth));
        } else {
          layer.clearSample();
        }
      } else {
        layer.clearSample();
      }
      // Shadows extend past the pane, and GooGlass children occupy its layout rectangle.
      clip = clip.intersect(
        MatrixUtils.transformRect(local, s._shapeBounds.expandToInclude(Offset.zero & s.size).inflate(100)),
      );
    }
    final known =
        layer is PictureLayer ||
        layer is _GlassPaneLayer ||
        layer is _GlassHostLayer ||
        layer is OffsetLayer ||
        layer is ClipRectLayer ||
        layer is ClipRRectLayer ||
        layer is ClipRSuperellipseLayer ||
        layer is ClipPathLayer ||
        layer is ColorFilterLayer ||
        layer is AnnotatedRegionLayer ||
        layer is LeaderLayer ||
        layer.runtimeType == ContainerLayer;
    final parts = <_ScenePart>[];
    if (layer is ContainerLayer && !clip.isEmpty) {
      for (Layer? child = layer.firstChild; child != null; child = child.nextSibling) {
        parts.add(read(child, matrix, clip, supported: supported && known));
      }
    }
    return _ScenePart(layer, index, _next, clip, parts, known);
  }
}

class _ScenePart {
  _ScenePart(this.layer, this.start, this.end, this.coverage, this.children, this.known);
  final Layer layer;
  final int start, end;
  final Rect coverage;
  final List<_ScenePart> children;
  final bool known;
  late final bool containsPane = layer is _GlassPaneLayer || children.any((child) => child.containsPane);

  /// A null canvas collects a comparable description of the visible prefix.
  /// Empty ancestor branches leave no key, so a moving pane cannot dirty its
  /// own input. Replaying the same prefix preserves group opacity and clips.
  bool replay(_GlassSlot slot, Canvas? canvas, List<Object?> key) {
    if (start >= slot.index || !coverage.overlaps(slot.region)) return true;
    final layer = this.layer;
    if (!known) return false;
    if (layer is _GlassPaneLayer &&
        !layer.visibleBounds.overlaps(slot.pane.visibleBounds) &&
        end <= slot.index &&
        !children.any((child) => child.containsPane)) {
      // Non-overlapping controls lie on the same optical plane. Their padded
      // sample rectangles can overlap without forming a stack of lenses.
      return true;
    }
    if (layer is PictureLayer) {
      final picture = layer.picture;
      if (picture != null) {
        key.add(picture);
        canvas?.drawPicture(picture);
      }
      return true;
    }
    final before = key.length;
    canvas?.save();
    if (layer is OffsetLayer && layer.offset != Offset.zero) {
      key.add(layer.offset);
      canvas?.translate(layer.offset.dx, layer.offset.dy);
    }
    if (layer is LeaderLayer && layer.offset != Offset.zero) {
      key.add(layer.offset);
      canvas?.translate(layer.offset.dx, layer.offset.dy);
    }
    if (layer is TransformLayer && layer.transform != null) {
      key.addAll(layer.transform!.storage);
      canvas?.transform(layer.transform!.storage);
    }
    var group = false;
    if (layer is OpacityLayer && layer.alpha != 255 && end <= slot.index) {
      key.add(('alpha', layer.alpha));
      group = true;
      canvas?.saveLayer(null, Paint()..color = Color.fromARGB(layer.alpha!, 255, 255, 255));
    } else if (layer is ImageFilterLayer && end <= slot.index) {
      key.add(layer.imageFilter);
      group = true;
      canvas?.saveLayer(null, Paint()..imageFilter = layer.imageFilter);
    } else if (layer is ColorFilterLayer && end <= slot.index) {
      key.add(layer.colorFilter);
      group = true;
      canvas?.saveLayer(null, Paint()..colorFilter = layer.colorFilter);
    }
    if (layer is ClipRectLayer) {
      key.add((layer.clipRect, layer.clipBehavior));
      canvas?.clipRect(layer.clipRect!, doAntiAlias: layer.clipBehavior != Clip.hardEdge);
    } else if (layer is ClipRRectLayer) {
      key.add((layer.clipRRect, layer.clipBehavior));
      canvas?.clipRRect(layer.clipRRect!, doAntiAlias: layer.clipBehavior != Clip.hardEdge);
    } else if (layer is ClipRSuperellipseLayer) {
      key.add((layer.clipRSuperellipse, layer.clipBehavior));
      canvas?.clipRSuperellipse(layer.clipRSuperellipse!, doAntiAlias: layer.clipBehavior != Clip.hardEdge);
    } else if (layer is ClipPathLayer) {
      key.add((layer.clipPath, layer.clipBehavior));
      canvas?.clipPath(layer.clipPath!, doAntiAlias: layer.clipBehavior != Clip.hardEdge);
    }
    final clipMode = switch (layer) {
      ClipRectLayer l => l.clipBehavior,
      ClipRRectLayer l => l.clipBehavior,
      ClipRSuperellipseLayer l => l.clipBehavior,
      ClipPathLayer l => l.clipBehavior,
      _ => null,
    };
    final isolatedClip = clipMode == Clip.antiAliasWithSaveLayer && end <= slot.index;
    if (isolatedClip) canvas?.saveLayer(null, Paint());
    final stateEnd = key.length;
    var ok = true;
    if (layer is _GlassPaneLayer &&
        layer.visibleBounds.overlaps(slot.region) &&
        (layer.visibleBounds.overlaps(slot.pane.visibleBounds) || end > slot.index)) {
      if (layer.available && layer.sample != null) {
        key.add((layer.sample, layer.offset));
        if (canvas != null) {
          canvas.save();
          canvas.translate(layer.offset.dx, layer.offset.dy);
          canvas.drawPicture(layer.sample!);
          canvas.restore();
        }
      } else {
        ok = false;
      }
    }
    for (final child in children) {
      if (child.start >= slot.index || !ok) break;
      ok = child.replay(slot, canvas, key);
    }
    if (isolatedClip) canvas?.restore();
    if (group) canvas?.restore();
    canvas?.restore();
    if (key.length == stateEnd) {
      key.length = before;
    } else if (stateEnd > before) {
      key.add(null);
    }
    return ok;
  }
}

typedef _CachedTile = ({
  List<Object?> signature,
  Rect region,
  double scale,
  double sigma,
  Rect atlasRect,
});

class _CapturePage {
  ui.Image? _image;
  List<Object?> _key = const [];
  List<_CachedTile> _tiles = const [];

  void update(_ScenePart root, List<_GlassSlot> requests) {
    final key = <Object?>[];
    final slots = <_GlassSlot>[];
    final signatures = <List<Object?>>[];
    final members = <List<_GlassSlot>>[];
    for (final request in requests) {
      final signature = <Object?>[];
      if (!root.replay(request, null, signature)) {
        request.pane.clearSample();
        continue;
      }
      var attached = false;
      for (var i = 0; i < slots.length; i++) {
        final tile = slots[i];
        if (request.scale != tile.scale || request.sigma != tile.sigma || !listEquals(signatures[i], signature)) {
          continue;
        }
        final oldRegion = tile.region;
        final union = oldRegion.expandToInclude(request.region);
        if (union.width * union.height >
                1.6 * (oldRegion.width * oldRegion.height + request.region.width * request.region.height) ||
            union.longestSide * tile.scale > 1536 ||
            (union.height * tile.scale).ceil() > tile.height + request.height) {
          continue;
        }
        tile.region = union;
        final unionSignature = <Object?>[];
        if (root.replay(tile, null, unionSignature) && listEquals(unionSignature, signature)) {
          members[i].add(request);
          attached = true;
          break;
        }
        tile.region = oldRegion;
      }
      if (!attached) {
        // Keep the visible request's own bounds intact for its UV clamp.
        slots.add(
          _GlassSlot(request.pane, request.index, request.toHost, request.region, request.scale, request.sigma),
        );
        signatures.add(signature);
        members.add([request]);
      }
    }
    var width = 0, height = 0, x = 0, y = 0, rowHeight = 0;
    for (var i = 0; i < slots.length; i++) {
      final slot = slots[i];
      if (x > 0 && x + slot.width > 2048) {
        y += rowHeight;
        x = 0;
        rowHeight = 0;
      }
      slot.origin = Offset(x.toDouble(), y.toDouble());
      x += slot.width;
      rowHeight = math.max(rowHeight, slot.height);
      width = math.max(width, x);
      height = math.max(height, y + rowHeight);
      key
        ..addAll(signatures[i])
        ..add((slot.region, slot.origin, slot.scale, slot.sigma));
    }
    if (slots.isEmpty) {
      dispose();
      return;
    }
    if (_image == null || !listEquals(_key, key)) {
      // Carry unchanged tiles forward from the previous atlas on Impeller
      // (skipped on Skia, where drawImageRect retains the source image chain).
      final prevImage = _image;
      final canCarry = prevImage != null && ui.ImageFilter.isShaderFilterSupported;
      final nextTiles = <_CachedTile>[];
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      for (var i = 0; i < slots.length; i++) {
        final slot = slots[i];
        final sig = signatures[i];
        final tile = slot.origin & Size(slot.width.toDouble(), slot.height.toDouble());
        _CachedTile? carried;
        if (canCarry) {
          for (final prev in _tiles) {
            if (prev.scale == slot.scale &&
                prev.sigma == slot.sigma &&
                prev.region == slot.region &&
                prev.atlasRect.size == tile.size &&
                listEquals(prev.signature, sig)) {
              carried = prev;
              break;
            }
          }
        }
        if (carried != null && prevImage != null) {
          canvas.drawImageRect(
            prevImage,
            carried.atlasRect,
            tile,
            Paint()
              ..filterQuality = FilterQuality.none
              ..blendMode = BlendMode.src,
          );
          if (GlassCaptureHost._profile || kDebugMode) GlassCaptureHost.reusedTiles++;
        } else {
          canvas.save();
          canvas.clipRect(tile);
          if (slot.sigma > 0) {
            final blur = slot.sigma * slot.scale;
            canvas.saveLayer(
              tile,
              Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur, tileMode: TileMode.clamp),
            );
          }
          // Restore the tile transform before resolving its blur in atlas pixels.
          canvas.save();
          canvas.translate(slot.origin.dx, slot.origin.dy);
          canvas.scale(slot.scale);
          canvas.translate(-slot.region.left, -slot.region.top);
          root.replay(slot, canvas, <Object?>[]);
          canvas.restore();
          if (slot.sigma > 0) canvas.restore();
          canvas.restore();
        }
        nextTiles.add((
          signature: sig,
          region: slot.region,
          scale: slot.scale,
          sigma: slot.sigma,
          atlasRect: tile,
        ));
      }
      final picture = recorder.endRecording();
      final next = picture.toImageSync(width, height);
      picture.dispose();
      assert(() {
        if (_image == null) GlassCaptureHost.liveCaptureImages++;
        return true;
      }());
      _image?.dispose();
      _image = next;
      _key = key;
      _tiles = nextTiles;
      if (GlassCaptureHost._profile || kDebugMode) GlassCaptureHost.captures++;
      if (GlassCaptureHost._profile) GlassCaptureHost.sampledPixels += width * height;
    }
    for (var i = 0; i < slots.length; i++) {
      final tile = slots[i];
      for (final pane in members[i]) {
        pane.origin = tile.origin + (pane.region.topLeft - tile.region.topLeft) * pane.scale;
        pane.pane.useSample(pane, _image!);
      }
    }
  }

  void dispose() {
    assert(() {
      if (_image != null) GlassCaptureHost.liveCaptureImages--;
      return true;
    }());
    _image?.dispose();
    _image = null;
    _key = const [];
    _tiles = const [];
  }
}
