import 'dart:io';

import 'package:flutter/services.dart';

import '../state/app_controller.dart';

/// Opens PDFs handed to the app by the OS: command-line arguments, Finder /
/// Explorer "Open With", window file drops on Windows and macOS, and
/// view/share intents on Android.
abstract final class ExternalFiles {
  static const _channel = MethodChannel('lumina/open_file');

  static Future<void> attach(AppController app, List<String> args) async {
    final startupPdfs = <String>[];
    for (final a in args) {
      if (a.toLowerCase().endsWith('.pdf') && await File(a).exists()) {
        startupPdfs.add(a);
      }
    }
    if (startupPdfs.isNotEmpty) {
      await app.openExternalPaths(startupPdfs);
    }
    if (!Platform.isAndroid && !Platform.isWindows && !Platform.isMacOS) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openFile') {
        if (call.arguments is String) {
          await app.openExternalPaths([call.arguments as String]);
        } else if (call.arguments is Map) {
          final map = call.arguments as Map;
          final path = map['path'];
          final migratedFrom = map['migratedFrom'];
          if (path is String && path.isNotEmpty) {
            if (migratedFrom is String && migratedFrom.isNotEmpty) {
              await app.relocateRecent(migratedFrom, path);
            }
            await app.openExternalPaths([path]);
          }
        }
      } else if (call.method == 'openFiles' && call.arguments is List) {
        final paths = [
          for (final item in call.arguments as List)
            if (item is String && item.isNotEmpty) item,
        ];
        if (paths.isNotEmpty) await app.openExternalPaths(paths);
      }
      return null;
    });
    try {
      final initial = await _channel.invokeMethod<String>('getInitialFile');
      if (initial != null && initial.isNotEmpty) {
        await app.openExternalPaths([initial]);
      }
    } catch (_) {}
  }
}
