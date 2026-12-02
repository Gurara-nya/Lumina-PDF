part of 'glass_profile.dart';

Future<Uint8List> _openingFixture(bool illustrated) async {
  final document = pw.Document();
  final images = <pw.RawImage>[];
  var random = 125;
  if (illustrated) {
    for (var image = 0; image < 3; image++) {
      const width = 900, height = 1200;
      final bytes = Uint8List(width * height * 4);
      for (var i = 0; i < bytes.length; i += 4) {
        for (var channel = 0; channel < 3; channel++) {
          random = (1664525 * random + 1013904223) & 0xffffffff;
          bytes[i + channel] = random >> 24;
        }
        bytes[i + 3] = 255;
      }
      images.add(pw.RawImage(bytes: bytes, width: width, height: height));
    }
  }
  for (var n = 0; n < (illustrated ? 160 : 24); n++) {
    final page = n;
    document.addPage(
      pw.Page(
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text('Opening sample - page $page', style: pw.TextStyle(fontSize: 24)),
            if (illustrated) pw.Image(images[page % images.length], width: 320, height: 400),
            for (var row = 0; row < (illustrated ? 12 : 28); row++)
              pw.Text('Paragraph $row. A reproducible document with selectable text.'),
          ],
        ),
      ),
    );
  }
  return document.save();
}

Future<void> _profileOpening() async {
  final rootKey = GlobalKey();
  final work = await Directory.systemTemp.createTemp('lumina-opening-profile-');
  final out = Directory(
    p.join(
      (Platform.isAndroid ? (await getExternalStorageDirectory())! : File(Platform.resolvedExecutable).parent).path,
      'open-profile',
    ),
  );
  await out.create(recursive: true);
  final app = _FixtureApp(work);
  await app.updatePrefs((prefs) => prefs.copyWith(autoSaveToPdf: false));
  final posture = ValueNotifier(0);
  final samples = <(String, File, int)>[];
  final timings = <ui.FrameTiming>[];
  final collect = timings.addAll;
  final result = <Map<String, Object>>[];
  final renders = <String>{};
  try {
    for (final heavy in [false, true]) {
      final name = heavy ? 'illustrated160' : 'text24';
      final file = File(p.join(work.path, '$name.pdf'));
      await file.writeAsBytes(await _openingFixture(heavy), flush: true);
      samples.add((name, file, await file.length()));
      await app.restoreRecent(
        RecentDocument(
          path: file.path,
          title: name,
          lastOpenedAt: DateTime.utc(2026, 1, heavy ? 2 : 1),
          pageCount: heavy ? 160 : 24,
        ),
      );
    }
    runApp(
      RepaintBoundary(
        key: rootKey,
        child: ValueListenableBuilder<int>(
          valueListenable: posture,
          child: LuminaApp(app: app),
          builder: (context, mode, child) {
            final media = MediaQuery.of(context), size = MediaQuery.sizeOf(context);
            final features = switch (mode) {
              1 => [
                ui.DisplayFeature(
                  bounds: Rect.fromLTWH(size.width / 2 - 6, 0, 12, size.height),
                  type: ui.DisplayFeatureType.hinge,
                  state: ui.DisplayFeatureState.postureFlat,
                ),
              ],
              2 => [
                ui.DisplayFeature(
                  bounds: Rect.fromLTWH(0, size.height / 2, size.width, 0),
                  type: ui.DisplayFeatureType.fold,
                  state: ui.DisplayFeatureState.postureHalfOpened,
                ),
              ],
              _ => media.displayFeatures,
            };
            return MediaQuery(
              data: media.copyWith(displayFeatures: features),
              child: child!,
            );
          },
        ),
      ),
    );
    await _delay(1500);
    WidgetsBinding.instance.addTimingsCallback(collect);
    for (var run = 1; run <= 3; run++) {
      for (final (name, file, size) in samples) {
        final root = rootKey.currentContext! as Element;
        final shelfText = _elements(root).where((e) => e.widget is Text && (e.widget as Text).data == name).firstOrNull;
        RenderBox? card;
        shelfText?.visitAncestorElements((e) {
          if (e.widget is Panel) {
            card = e.renderObject as RenderBox?;
            return false;
          }
          return true;
        });
        final at = card;
        final origin = at != null && at.hasSize
            ? at.localToGlobal(Offset.zero) & at.size
            : const Rect.fromLTWH(40, 165, 180, 125);
        final start = developer.Timeline.now;
        final tab = await app.openDocument(file.path, origin: origin);
        if (tab.status != TabStatus.ready || tab.renderPath == null) throw StateError('Preparation failed for $name');
        renders.add(tab.renderPath!);
        final prepared = developer.Timeline.now;
        PdfViewerController? viewer;
        Element? viewerElement;
        for (var i = 0; i < 400 && viewer == null; i++) {
          await WidgetsBinding.instance.endOfFrame;
          for (final e in _elements(root)) {
            final w = e.widget;
            if (w is PdfViewer && w.controller != null) {
              viewer = w.controller;
              viewerElement = e;
              break;
            }
          }
        }
        if (viewer == null) throw StateError('Reader not mounted for $name');
        final state = viewer.visibleRenderState;
        final painted = Completer<int>();
        void check() {
          if (painted.isCompleted) return;
          if (state.value == PdfVisibleRenderState.ready) painted.complete(developer.Timeline.now);
          if (state.value == PdfVisibleRenderState.failed) painted.completeError(StateError('Viewport render failed'));
        }

        state.addListener(check);
        final int first;
        try {
          check();
          first = await painted.future.timeout(const Duration(seconds: 20));
        } finally {
          state.removeListener(check);
        }
        final element = viewerElement!;
        final veil = _elements(root).where((e) => e.widget.key == const ValueKey('reading paper veil')).firstOrNull;
        final parents = <Element>[];
        element.visitAncestorElements((e) {
          if (e.widget is Opacity || e.widget is FadeTransition || e.widget is ClipRSuperellipse) parents.add(e);
          return true;
        });
        double visibility() {
          var alpha = 1.0;
          for (final parent in parents) {
            if (!parent.mounted) continue;
            final w = parent.widget;
            if (w is Opacity) alpha *= w.opacity;
            if (w is FadeTransition) alpha *= w.opacity.value;
          }
          if (veil != null && veil.mounted && veil.widget is ColoredBox) {
            alpha *= 1 - (veil.widget as ColoredBox).color.a;
          }
          return alpha;
        }

        final viewBox = element.renderObject! as RenderBox;
        bool nearlyFull() {
          final scale =
              (viewBox.localToGlobal(Offset(viewBox.size.width, 0)) - viewBox.localToGlobal(Offset.zero)).distance /
              viewBox.size.width;
          if (scale < .90) return false;
          for (final e in parents) {
            if (!e.mounted) continue;
            final w = e.widget;
            if (w is ClipRSuperellipse && w.clipper != null) {
              final box = e.renderObject as RenderBox;
              final clip = w.clipper!.getClip(box.size).outerRect;
              if (clip.width < box.size.width * .90 || clip.height < box.size.height * .90) return false;
            }
          }
          return true;
        }

        while (visibility() < .70 || !nearlyFull()) {
          if (developer.Timeline.now - first > 3000000) throw StateError('Opening transition failed to reveal $name');
          await WidgetsBinding.instance.endOfFrame;
        }
        final presented = developer.Timeline.now;
        final end = math.max(presented, start + 900000);
        await _delay(math.max(0, (end - developer.Timeline.now) ~/ 1000) + 1150);
        final frames = timings.where((f) {
          final t = f.timestampInMicroseconds(ui.FramePhase.buildStart);
          return t >= start && t <= end;
        }).toList();
        if (frames.isEmpty) throw StateError('No frames in opening window');
        final uiMs = frames.map((f) => f.buildDuration.inMicroseconds / 1000).toList()..sort();
        final rasterMs = frames.map((f) => f.rasterDuration.inMicroseconds / 1000).toList()..sort();
        final m = <String, Object>{
          'sample': name,
          'bytes': size,
          'run': run,
          'preparedMs': (prepared - start) / 1000,
          'visiblePaintMs': (first - start) / 1000,
          'presentedMs': (presented - start) / 1000,
          'windowMs': (end - start) / 1000,
          'frames': frames.length,
          'uiP90': uiMs[((uiMs.length - 1) * .9).round()],
          'rasterP90': rasterMs[((rasterMs.length - 1) * .9).round()],
          'uiMax': uiMs.last,
          'rasterMax': rasterMs.last,
          'over16ms': frames
              .where((f) => math.max(f.buildDuration.inMicroseconds, f.rasterDuration.inMicroseconds) > 16667)
              .length,
          'over8ms': frames
              .where((f) => math.max(f.buildDuration.inMicroseconds, f.rasterDuration.inMicroseconds) > 8333)
              .length,
        };
        result.add(m);
        debugPrint('OPEN_PROFILE $m');
        app.closeTab(tab.id);
        await _delay(900);
      }
    }
    await File(p.join(out.path, 'results.json'))
        .writeAsString(const JsonEncoder.withIndent('  ').convert(result), flush: true);
    if (const bool.fromEnvironment('LUMINA_LAYOUT_PREVIEW')) {
      Future<void> recordMotion(String label, void Function() start, {int durationMs = 580}) async {
        if (!Platform.isWindows) {
          start();
          return;
        }
        final recorded = <int>[];
        final clock = Stopwatch()..start();
        start();
        final recordDir = Directory(p.join(out.path, label));
        await recordDir.create(recursive: true);
        while (clock.elapsedMilliseconds < durationMs || recorded.length < 2) {
          await WidgetsBinding.instance.endOfFrame;
          final image = await (rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(
            pixelRatio: .6,
          );
          try {
            recorded.add(clock.elapsedMilliseconds);
            final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
            await File(p.join(recordDir.path, 'frame-${recorded.length}.png')).writeAsBytes(bytes.buffer.asUint8List());
          } finally {
            image.dispose();
          }
          await _delay(12);
        }
        await File(p.join(recordDir.path, 'timestamps.json')).writeAsString(jsonEncode(recorded));
      }

      late Future<OpenDocumentTab> opening;
      await recordMotion('open-motion', () {
        opening = app.openDocument(
          samples.first.$2.path,
          customTitle: '折叠屏阅读与手写批注的长标题示例：实验记录与页面导航.pdf',
          origin: const Rect.fromLTWH(42, 164, 174, 130),
        );
      });
      final tab = await opening;
      if (tab.renderPath != null) renders.add(tab.renderPath!);
      await _delay(850);
      final root = rootKey.currentContext! as Element;
      final bar = _element<ReaderTopBar>(root).widget as ReaderTopBar;
      bar.controller.addAnnotation(
        StickyNoteAnnotation(
          id: 'preview_note',
          pageNumber: 1,
          colorValue: 0xffefac37,
          opacity: 1,
          createdAt: DateTime.utc(2026, 12, 1),
          position: const NormPoint(.75, .12),
          content: '阅读标记',
        ),
      );
      Future<void> shot(String id) async {
        await WidgetsBinding.instance.endOfFrame;
        final image = await (rootKey.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
        try {
          final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          await File(p.join(out.path, '$id.png'))
              .writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
        } finally {
          image.dispose();
        }
      }

      await _delay(160);
      await shot('reading-dirty');
      final another = await app.openDocument(samples.last.$2.path);
      if (another.renderPath != null) renders.add(another.renderPath!);
      await _delay(650);
      await recordMotion('tab-motion', () => app.switchTab(tab.id));
      await _delay(320);
      Element activeReader() => _elements(root).firstWhere((e) => e.widget.key == ValueKey('reader_${tab.id}'));
      if (Platform.isWindows) {
        final actualBar = _element<ReaderTopBar>(activeReader());
        final trigger = _elements(actualBar)
            .firstWhere((e) => e.widget is Tooltip && (e.widget as Tooltip).message == '更多');
        await recordMotion('menu-motion', () {
          (actualBar.widget as ReaderTopBar).onMore(trigger);
          Timer(const Duration(milliseconds: 450), () {
            final nav = Navigator.of(trigger, rootNavigator: true);
            if (nav.canPop()) nav.pop();
          });
        }, durationMs: 820);
        final ctrl = (actualBar.widget as ReaderTopBar).controller;
        await recordMotion('search-motion', () {
          ctrl.setSearchActive(true);
          Timer(const Duration(milliseconds: 480), () => ctrl.setSearchActive(false));
        }, durationMs: 1000);
      }
      final layouts = <Map<String, Object>>[];
      void geometry(String name) {
        final view = (_element<PdfViewer>(activeReader()).widget as PdfViewer).controller!;
        final page = view.pageNumber!;
        final width = view.layout.pageLayouts[page - 1].width * view.currentZoom;
        layouts.add({
          'posture': name,
          'page': page,
          'pageWidth': width,
          'viewportWidth': view.viewSize.width,
          'zoom': view.currentZoom,
          'fits': width <= view.viewSize.width * 1.015,
        });
      }

      geometry('flat');
      for (final (mode, name) in [(1, 'book-posture'), (2, 'tabletop-posture')]) {
        if (mode == 1 && MediaQuery.sizeOf(_element<ReaderTopBar>(root)).width < 540) continue;
        posture.value = mode;
        await _delay(700);
        await shot(name);
        geometry(name);
      }
      await File(p.join(out.path, 'postures.json')).writeAsString(jsonEncode(layouts));
    }
  } catch (e, stack) {
    await File(p.join(out.path, 'error.txt')).writeAsString('$e\n$stack', flush: true);
    exitCode = 1;
  } finally {
    WidgetsBinding.instance.removeTimingsCallback(collect);
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    for (final path in renders) {
      await app.files.discardRenderCopy(path);
    }
    posture.dispose();
    app.dispose();
    await work.delete(recursive: true);
  }
  exit(exitCode);
}
