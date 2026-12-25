import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

/// Keeps a secret (the translation API key) in its own file, outside the
/// preferences. On Windows the bytes are sealed with DPAPI, so only the same
/// user on the same machine can read them back; on Android the file sits in
/// the app's private storage and is left out of backups.
class SecretStore {
  SecretStore({Future<Directory> Function()? directory}) : _directory = directory ?? _defaultDirectory;

  final Future<Directory> Function() _directory;

  static Future<Directory> _defaultDirectory() async {
    final base = await getApplicationSupportDirectory();
    return Directory(p.join(base.path, 'secrets'));
  }

  Future<File> _file(String name) async => File(p.join((await _directory()).path, '$name.secret'));

  Future<String?> read(String name) async {
    final file = await _file(name);
    if (!await file.exists()) return null;
    final text = (await file.readAsString()).trim();
    final colon = text.indexOf(':');
    if (colon < 0) return null;
    final bytes = base64Decode(text.substring(colon + 1));
    return switch (text.substring(0, colon)) {
      'dpapi' => Platform.isWindows ? utf8.decode(_Dpapi.unprotect(bytes)) : null,
      'plain' => utf8.decode(bytes),
      _ => null,
    };
  }

  /// Stores [value], or forgets the secret when it is empty.
  Future<void> write(String name, String value) async {
    final file = await _file(name);
    if (value.isEmpty) {
      if (await file.exists()) await file.delete();
      return;
    }
    await file.parent.create(recursive: true);
    if (!Platform.isWindows && !Platform.isAndroid) {
      try {
        await Process.run('/bin/chmod', ['700', file.parent.path]);
      } catch (_) {}
    }
    final raw = Uint8List.fromList(utf8.encode(value));
    String sealed;
    try {
      sealed = Platform.isWindows ? 'dpapi:${base64Encode(_Dpapi.protect(raw))}' : 'plain:${base64Encode(raw)}';
    } catch (_) {
      sealed = 'plain:${base64Encode(raw)}';
    }
    final temp = File('${file.path}.${const Uuid().v4()}.tmp');
    try {
      await temp.writeAsString(sealed, flush: true);
      if (!Platform.isWindows && !Platform.isAndroid) {
        try {
          await Process.run('/bin/chmod', ['600', temp.path]);
        } catch (_) {}
      }
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }
}

final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

/// CryptProtectData / CryptUnprotectData in the current user's scope.
abstract final class _Dpapi {
  static const _uiForbidden = 0x1;

  static final _crypt32 = DynamicLibrary.open('crypt32.dll');
  static final _kernel32 = DynamicLibrary.open('kernel32.dll');

  static final _protect = _crypt32
      .lookupFunction<
        Int32 Function(
          Pointer<_DataBlob>,
          Pointer<Utf16>,
          Pointer<_DataBlob>,
          Pointer<Void>,
          Pointer<Void>,
          Uint32,
          Pointer<_DataBlob>,
        ),
        int Function(
          Pointer<_DataBlob>,
          Pointer<Utf16>,
          Pointer<_DataBlob>,
          Pointer<Void>,
          Pointer<Void>,
          int,
          Pointer<_DataBlob>,
        )
      >('CryptProtectData');

  static final _unprotect = _crypt32
      .lookupFunction<
        Int32 Function(
          Pointer<_DataBlob>,
          Pointer<Pointer<Utf16>>,
          Pointer<_DataBlob>,
          Pointer<Void>,
          Pointer<Void>,
          Uint32,
          Pointer<_DataBlob>,
        ),
        int Function(
          Pointer<_DataBlob>,
          Pointer<Pointer<Utf16>>,
          Pointer<_DataBlob>,
          Pointer<Void>,
          Pointer<Void>,
          int,
          Pointer<_DataBlob>,
        )
      >('CryptUnprotectData');

  static final _localFree = _kernel32.lookupFunction<IntPtr Function(Pointer<Void>), int Function(Pointer<Void>)>(
    'LocalFree',
  );

  static Uint8List protect(Uint8List data) =>
      _run(data, (input, output) => _protect(input, nullptr, nullptr, nullptr, nullptr, _uiForbidden, output));

  static Uint8List unprotect(Uint8List data) =>
      _run(data, (input, output) => _unprotect(input, nullptr, nullptr, nullptr, nullptr, _uiForbidden, output));

  static Uint8List _run(Uint8List data, int Function(Pointer<_DataBlob> input, Pointer<_DataBlob> output) call) =>
      using((arena) {
        final input = arena<_DataBlob>(), output = arena<_DataBlob>();
        final bytes = arena<Uint8>(data.isEmpty ? 1 : data.length);
        bytes.asTypedList(data.length).setAll(0, data);
        input.ref
          ..cbData = data.length
          ..pbData = bytes;
        if (call(input, output) == 0) throw const OSError('DPAPI failed');
        try {
          return Uint8List.fromList(output.ref.pbData.asTypedList(output.ref.cbData));
        } finally {
          _localFree(output.ref.pbData.cast());
        }
      });
}
