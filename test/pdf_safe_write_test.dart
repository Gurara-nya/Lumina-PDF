import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:lumina_pdf/models/annotation.dart';
import 'package:lumina_pdf/pdf/pdf_annotations.dart';
import 'package:lumina_pdf/pdf/pdf_core.dart';
import 'package:lumina_pdf/services/document_file_service.dart';

Uint8List _document({int padding = 0}) {
  final text = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>',
    '(test document)',
    if (padding > 0) '<< /Length $padding >>\nstream\n${' ' * padding}\nendstream',
  ];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(text.length);
    text.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = text.length;
  text.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f\r\n');
  for (final offset in offsets) {
    text.write('${offset.toString().padLeft(10, '0')} 00000 n\r\n');
  }
  text.write('trailer\n<< /Root 1 0 R /Size ${objects.length + 1} >>\nstartxref\n$xref\n%%EOF\n');
  return Uint8List.fromList(ascii.encode(text.toString()));
}

StickyNoteAnnotation _note(int page) => StickyNoteAnnotation(
  id: 'note$page',
  pageNumber: page,
  colorValue: 0xffffff00,
  opacity: 1,
  createdAt: DateTime.utc(2026),
  position: const NormPoint(.3, .3),
  title: 'test',
  content: 'note',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('large clean PDF prepares a byte-identical render copy with the opening signature', () async {
    final temp = await Directory.systemTemp.createTemp('lumina-large-copy-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => temp.path);
    final service = DocumentFileService();
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await temp.delete(recursive: true);
    });
    final source = File('${temp.path}/large.pdf')..writeAsBytesSync(_document(padding: 16 * 1024 * 1024));
    final prepared = await service.prepare(source.path);
    addTearDown(() => service.discardRenderCopy(prepared.renderPath));
    expect(prepared.canWriteAnnotations, isTrue);
    expect(prepared.sourceSignature, isNotNull);
    expect(prepared.embedded.sourceSignature, prepared.sourceSignature);
    expect(await File(prepared.renderPath).length(), prepared.fileSize);
    expect(await sha256.bind(File(prepared.renderPath).openRead()).first, await sha256.bind(source.openRead()).first);
    final saved = await service.saveInto(
      source.path, [_note(1)], author: 'A', expectedSourceSignature: prepared.sourceSignature,
    );
    expect(saved.sourceSignature, isNot(prepared.sourceSignature));
    expect(PdfAnnotationIO.scan(source.readAsBytesSync()).hash, saved.hash);
  });

  test('parser bounds nesting, inflated output and predictor rows', () {
    final nested = ascii.encode('${'[' * 65}0${']' * 65}');
    expect(() => PdfParser(nested).parseObject(), throwsA(isA<PdfFormatError>()));
    final stream = PdfStream(
      PdfDict({'Filter': pdfName('FlateDecode')}),
      Uint8List.fromList(zlib.encode(List.filled(64, 0))),
    );
    expect(decodeStream(stream, null, maxDecodedBytes: 64), hasLength(64));
    expect(() => decodeStream(stream, null, maxDecodedBytes: 63), throwsA(isA<PdfFormatError>()));
    stream.dict['DecodeParms'] = PdfDict({'Predictor': const PdfNum(12), 'Columns': const PdfNum(100)});
    expect(() => decodeStream(stream, null), throwsA(isA<PdfFormatError>()));
  });

  test('xref tombstones mask older entries and cached objects respect generation', () {
    final bytes = _document();
    final original = PdfFile.parse(bytes);
    expect(original.getObject(const PdfRef(4)), isA<PdfStr>());
    expect(original.getObject(const PdfRef(4, 1)), same(PdfNull.instance));
    final update = ascii.encode(
      'xref\n4 1\n0000000000 00001 f\r\ntrailer\n'
      '<< /Size 5 /Root 1 0 R /Prev ${original.startXref} >>\nstartxref\n${bytes.length}\n%%EOF\n',
    );
    final revised = PdfFile.parse(Uint8List.fromList([...bytes, ...update]));
    expect(revised.reconstructed, isFalse);
    expect(revised.getObject(const PdfRef(4)), same(PdfNull.instance));
    expect(revised.xrefEntries[4]!.type, 0);
  });

  test('recovered xrefs can be viewed and cannot overwrite the original', () async {
    final raw = ascii.decode(_document()).replaceFirst(RegExp(r'startxref\n\d+'), 'startxref\n0');
    final damaged = ascii.encode(raw);
    final (embedded, _) = PdfAnnotationIO.prepareForViewing(damaged);
    expect(embedded.pageCount, 1);
    expect(embedded.reconstructed, isTrue);
    final temp = await Directory.systemTemp.createTemp('lumina-reconstructed-');
    addTearDown(() => temp.delete(recursive: true));
    final file = File('${temp.path}/recovered.pdf')..writeAsBytesSync(damaged);
    await expectLater(
      DocumentFileService().saveInto(file.path, [_note(1)], author: 'A'),
      throwsA(isA<PdfFormatError>()),
    );
    expect(file.readAsBytesSync(), damaged);
  });

  test('hash counts only written marks and an altered revision keeps its source bytes', () {
    final original = _document();
    final result = PdfAnnotationIO.writeWithHash(original, [
      _note(1),
      _note(2),
    ], options: const AnnotationWriteOptions(appendIndexPages: true));
    final scan = PdfAnnotationIO.scan(result.bytes);
    expect(scan.lumina, hasLength(1));
    expect(result.hash, scan.hash);
    expect(scan.luminaBase, original.length);
    final changed = Uint8List.fromList(result.bytes);
    final marker = latin1.decode(changed).indexOf('Revision-SHA256 ') + 'Revision-SHA256 '.length;
    changed[marker] = changed[marker] == 0x30 ? 0x31 : 0x30;
    expect(PdfAnnotationIO.scan(changed).luminaBase, isNull);
    final next = PdfAnnotationIO.removeLumina(changed);
    expect(Uint8List.sublistView(next, 0, changed.length), changed);
  });

  test('save and revert compare and advance the source signature', () async {
    final temp = await Directory.systemTemp.createTemp('lumina-safe-save-');
    addTearDown(() => temp.delete(recursive: true));
    final original = _document();
    final source = File('${temp.path}/source.pdf')..writeAsBytesSync(original);
    final service = DocumentFileService();
    final saved = await service.saveInto(source.path, [_note(1)], author: 'A');
    expect(saved.hash, PdfAnnotationIO.scan(source.readAsBytesSync()).hash);
    expect(saved.sourceSignature, isNotNull);
    final signature = await service.revertWithSignature(source.path, expectedSourceSignature: saved.sourceSignature);
    expect(source.readAsBytesSync(), original);
    expect(signature, isNot(saved.sourceSignature));
    final external = Uint8List.fromList(original);
    external[external.indexOf(0x74)] = 0x54;
    final time = source.lastModifiedSync();
    source.writeAsBytesSync(external);
    source.setLastModifiedSync(time);
    await expectLater(
      service.saveInto(source.path, [], author: 'A', expectedSourceSignature: signature),
      throwsA(isA<ExternalFileModifiedException>()),
    );
    await expectLater(
      service.revert(source.path, expectedSourceSignature: signature),
      throwsA(isA<ExternalFileModifiedException>()),
    );
    expect(source.readAsBytesSync(), external);
    expect(temp.listSync(), hasLength(1));
  });

  test('Windows replacement denial leaves original bytes and cleans the temporary file', () async {
    final temp = await Directory.systemTemp.createTemp('lumina-read-only-');
    final original = _document();
    final source = File('${temp.path}/locked.pdf')..writeAsBytesSync(original);
    addTearDown(() async {
      await Process.run('attrib.exe', ['-R', source.path]);
      await temp.delete(recursive: true);
    });
    expect((await Process.run('attrib.exe', ['+R', source.path])).exitCode, 0);
    await expectLater(
      DocumentFileService().saveInto(source.path, [_note(1)], author: 'A'),
      throwsA(isA<FileSystemException>()),
    );
    expect(source.readAsBytesSync(), original);
    expect(temp.listSync(), hasLength(1));
  }, skip: !Platform.isWindows);
}
