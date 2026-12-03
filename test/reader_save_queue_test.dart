import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/models/document_session.dart';
import 'package:lumina_pdf/pdf/pdf_annotations.dart';
import 'package:lumina_pdf/services/document_file_service.dart';
import 'package:lumina_pdf/services/storage_service.dart';
import 'package:lumina_pdf/state/reader_controller.dart';
import 'package:lumina_pdf/widgets/reader/page_layer.dart';
import 'package:material_ui/material_ui.dart';

class _Storage extends StorageService {
  @override
  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) async {}
}

class _SlowSidecar extends _Storage {
  final writing = Completer<void>(), release = Completer<void>();
  @override
  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) async {
    if (!writing.isCompleted) {
      writing.complete();
      await release.future;
    }
  }
}

class _Files extends DocumentFileService {
  final started = Completer<void>(), release = Completer<void>();
  final writes = <List<String>>[], signatures = <String?>[];

  @override
  Future<SaveOutcome> saveInto(
    String path,
    List<PdfAnnotation> annotations, {
    required String author,
    Map<String, String> quotes = const {},
    String? expectedSourceSignature,
  }) async {
    writes.add([for (final mark in annotations) mark.id]);
    signatures.add(expectedSourceSignature);
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    return SaveOutcome(path: path, hash: 'hash${writes.length}', bytesWritten: 1, sourceSignature: 's${writes.length}');
  }

  @override
  Future<String?> revertWithSignature(String path, {String? expectedSourceSignature}) async {
    signatures.add(expectedSourceSignature);
    return 'detached';
  }
}

ReaderController _reader(_Files files, {StorageService? storage}) => ReaderController(
  filePath: 'paper.pdf',
  title: 'paper',
  author: 'test',
  storage: storage ?? _Storage(),
  files: files,
  canWrite: true,
  sourceSignature: 'start',
);

PdfAnnotation _note(String id, int page) => StickyNoteAnnotation(
  id: id,
  pageNumber: page,
  colorValue: 0xff112233,
  opacity: 1,
  createdAt: DateTime.utc(2026),
  position: const NormPoint(.1, .1),
  content: id,
);

void main() {
  test('an edit while the sidecar settles is included before the save completes', () async {
    final files = _Files(), storage = _SlowSidecar();
    final reader = _reader(files, storage: storage);
    addTearDown(reader.dispose);
    await reader.loadPersistedState(EmbeddedAnnotations.empty, snapshot: DocumentAnnotationBundle.empty());
    reader.addAnnotation(_note('a', 1));
    final save = reader.saveToPdf();
    await files.started.future;
    files.release.complete();
    await storage.writing.future;
    reader.addAnnotation(_note('b', 1));
    storage.release.complete();
    expect(await save, isTrue);
    expect(files.writes.last, ['a', 'b']);
    expect(reader.pdfDirty, isFalse);
  });

  test('edits during save are drained before detach and later saves use the new signature', () async {
    final files = _Files(), reader = _reader(files);
    addTearDown(reader.dispose);
    await reader.loadPersistedState(EmbeddedAnnotations.empty, snapshot: DocumentAnnotationBundle.empty());
    reader.addAnnotation(_note('a', 1));
    final original = reader.currentBundleSnapshot();
    final first = reader.saveToPdf();
    await files.started.future;
    reader.addAnnotation(_note('b', 2));
    final detach = reader.detachFromPdf();
    expect(files.signatures, ['start']);
    expect(reader.mutationVersion, 2);
    files.release.complete();
    expect(await first, isTrue);
    expect(await detach, isTrue);
    expect(reader.syncState, PdfSyncState.detached);
    expect(reader.pdfDirty, isFalse);
    expect(files.writes, [
      ['a'],
      ['a', 'b'],
    ]);
    expect(files.signatures, ['start', 's1', 's2']);
    expect(original.annotations.map((a) => a.id), ['a']);
    expect(await reader.saveToPdf(force: true), isTrue);
    expect(files.signatures.last, 'detached');
  });

  test('empty transactions retain redo and grouped removals restore the page index', () {
    final reader = _reader(_Files());
    addTearDown(reader.dispose);
    reader.addAnnotations([_note('a', 1), _note('b', 2), _note('c', 2)]);
    reader.undo();
    final version = reader.mutationVersion;
    reader.beginTransaction();
    reader.removeAnnotation('missing');
    reader.commitTransaction();
    expect(reader.mutationVersion, version);
    expect(reader.canRedo, isTrue);
    reader.redo();
    expect(identical(reader.annotationsForPage(2), reader.annotationsForPage(2)), isTrue);
    reader.beginTransaction();
    reader.removeAnnotation('b');
    reader.removeAnnotation('c');
    expect(reader.annotationCountForPage(2), 0);
    reader.commitTransaction();
    reader.undo();
    expect(reader.annotationsForPage(2).map((a) => a.id), ['b', 'c']);
    expect(reader.annotationsForPage(1).single.id, 'a');
  });

  testWidgets('ink moves repaint the live layer and committed strokes own their points', (tester) async {
    final reader = _reader(_Files())..selectTool(AnnotationTool.pen);
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox.expand(
          child: PageAnnotationLayer(
            pageNumber: 1,
            pageSize: const Size(800, 600),
            controller: reader,
            darkPage: false,
            loadText: null,
            onCreateNote: (_, _) {},
            onCreateTextBox: (_, _) {},
            onOpenAnnotation: (_) {},
          ),
        ),
      ),
    );
    final pen = await tester.startGesture(const Offset(30, 30));
    await tester.pump();
    final paints = find.descendant(of: find.byType(PageAnnotationLayer), matching: find.byType(CustomPaint));
    final preview = tester.widgetList<CustomPaint>(paints).last;
    for (var x = 40; x <= 160; x += 10) {
      await pen.moveTo(Offset(x.toDouble(), 60));
      await tester.pump();
      expect(tester.widgetList<CustomPaint>(paints).last, same(preview));
    }
    await pen.up();
    await tester.pump();
    final stroke = reader.annotations.single as InkAnnotation;
    expect(stroke.points.length, greaterThan(10));
    await tester.tapAt(const Offset(100, 90));
    await tester.pump();
    expect(reader.annotations.length, 2);
    expect(stroke.points.length, greaterThan(10));
    expect(() => stroke.points.clear(), throwsUnsupportedError);
    await tester.pumpWidget(const SizedBox.shrink());
    reader.dispose();
  });
}
