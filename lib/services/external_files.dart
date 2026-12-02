import 'dart:io';

import 'package:flutter/services.dart';

import '../state/app_controller.dart';

/// Opens PDFs handed to the app by the OS: command-line arguments on
/// Windows ("Open with"), and view/share intents on Android.
abstract final class ExternalFiles {
  static const _channel = MethodChannel('lumina/open_file');

  static Future<void> attach(AppController app, List<String> args) async {
    for (final a in args) {
      if (a.toLowerCase().endsWith('.pdf') && await File(a).exists()) {
        await app.openExternal(a);
        break;
      }
    }
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openFile' && call.arguments is String) {
        await app.openExternal(call.arguments as String);
      }
      return null;
    });
    try {
      final initial = await _channel.invokeMethod<String>('getInitialFile');
      if (initial != null) await app.openExternal(initial);
    } catch (_) {}
  }
}
