import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../state/app_controller.dart';

/// Structured external open request (from CLI flags, PaperBase handoff ticket,
/// or Android `VIEW` / `SEND` intents).
class ExternalOpenRequest {
  const ExternalOpenRequest({
    required this.path,
    this.migratedFrom,
    this.writableUri,
    this.page,
    this.quote,
    this.paperbaseMarks = const [],
    this.reloadIfOpen = false,
  });

  final String path;
  final String? migratedFrom;
  final String? writableUri;
  final int? page;
  final String? quote;
  final List<Map<String, dynamic>> paperbaseMarks;
  final bool reloadIfOpen;

  ExternalOpenRequest mergeHandoff({
    int? handoffPage,
    String? handoffQuote,
    List<Map<String, dynamic>> handoffMarks = const [],
  }) => ExternalOpenRequest(
    path: path,
    migratedFrom: migratedFrom,
    writableUri: writableUri,
    page: page ?? handoffPage,
    quote: (quote != null && quote!.trim().isNotEmpty) ? quote : handoffQuote,
    paperbaseMarks: paperbaseMarks.isNotEmpty ? paperbaseMarks : handoffMarks,
    reloadIfOpen: reloadIfOpen,
  );
}

/// Opens PDFs handed to the app by the OS or sister apps (such as PaperBase):
/// command-line arguments (`--page=<N>`, `--quote=<text>`), Finder / Explorer
/// "Open With", PaperBase handoff tickets, and Android `VIEW`/`SEND` intents
/// (including writable `FileProvider` URIs for zero-copy round-trip saving).
abstract final class ExternalFiles {
  static const _channel = MethodChannel('lumina/open_file');

  static File get handoffFile =>
      File(p.join(Directory.systemTemp.path, 'lumina_paperbase_handoff.json'));

  /// Parses CLI arguments for `.pdf` paths plus optional `--page` and `--quote`
  /// / `--search` deep-link parameters.
  static List<ExternalOpenRequest> parseCliArgs(
    List<String> args, {
    bool checkExists = true,
  }) {
    int? page;
    String? quote;
    final paths = <String>[];

    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg.startsWith('--page=')) {
        page = int.tryParse(arg.substring('--page='.length).trim());
      } else if (arg == '--page' && i + 1 < args.length) {
        page = int.tryParse(args[++i].trim());
      } else if (arg.startsWith('--quote=')) {
        quote = arg.substring('--quote='.length).trim();
      } else if (arg.startsWith('--search=')) {
        quote = arg.substring('--search='.length).trim();
      } else if ((arg == '--quote' || arg == '--search') &&
          i + 1 < args.length) {
        quote = args[++i].trim();
      } else if (!arg.startsWith('--') && arg.toLowerCase().endsWith('.pdf')) {
        if (!checkExists || File(arg).existsSync()) {
          paths.add(arg);
        }
      }
    }

    return [
      for (final (idx, path) in paths.indexed)
        _withDesktopHandoff(
          ExternalOpenRequest(
            path: path,
            page: idx == 0 ? page : null,
            quote: idx == 0 ? quote : null,
          ),
        ),
    ];
  }

  static ExternalOpenRequest _withDesktopHandoff(ExternalOpenRequest req) {
    try {
      final file = handoffFile;
      if (!file.existsSync()) return req;
      final raw = jsonDecode(file.readAsStringSync());
      if (raw is! Map) return req;
      final ts = (raw['timestampMs'] as num?)?.toInt() ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if ((now - ts).abs() > 25000) {
        file.deleteSync();
        return req;
      }
      final targetPath = raw['path'] as String? ?? '';
      if (targetPath.isEmpty ||
          !p.equals(p.canonicalize(targetPath), p.canonicalize(req.path))) {
        return req;
      }
      file.deleteSync();
      final hPage = (raw['page'] as num?)?.toInt();
      final hQuote = (raw['quote'] as String?)?.trim();
      final hMarks = _decodeMarks(raw['marks']);
      return req.mergeHandoff(
        handoffPage: hPage != null && hPage > 0 ? hPage : null,
        handoffQuote: hQuote != null && hQuote.isNotEmpty ? hQuote : null,
        handoffMarks: hMarks,
      );
    } catch (_) {
      return req;
    }
  }

  static List<Map<String, dynamic>> _decodeMarks(Object? raw) {
    Object? source = raw;
    if (source is String && source.trim().isNotEmpty) {
      try {
        source = jsonDecode(source);
      } catch (_) {
        return const [];
      }
    }
    if (source is! List) return const [];
    return [
      for (final entry in source)
        if (entry is Map) entry.cast<String, dynamic>(),
    ];
  }

  static ExternalOpenRequest? _fromChannelPayload(Object? args) {
    if (args is String && args.isNotEmpty) {
      return _withDesktopHandoff(ExternalOpenRequest(path: args));
    }
    if (args is Map) {
      final path = args['path'];
      if (path is! String || path.isEmpty) return null;
      final page = (args['page'] as num?)?.toInt();
      final quote = (args['quote'] as String?)?.trim();
      final writableUri = args['writableUri'] as String?;
      final migratedFrom = args['migratedFrom'] as String?;
      final reloadIfOpen = args['reloadIfOpen'] as bool? ?? false;
      final marks = _decodeMarks(args['paperbaseMarks']);
      return _withDesktopHandoff(
        ExternalOpenRequest(
          path: path,
          migratedFrom:
              migratedFrom != null && migratedFrom.isNotEmpty
                  ? migratedFrom
                  : null,
          writableUri:
              writableUri != null && writableUri.isNotEmpty ? writableUri : null,
          page: page != null && page > 0 ? page : null,
          quote: quote != null && quote.isNotEmpty ? quote : null,
          paperbaseMarks: marks,
          reloadIfOpen: reloadIfOpen,
        ),
      );
    }
    return null;
  }

  /// Writes the local annotated PDF file back to an Android writable
  /// `content://` URI (e.g. a PDF opened from PaperBase via `FileProvider`).
  static Future<bool> writeBackContentUri(
    String localPath,
    String contentUri,
  ) async {
    if (!Platform.isAndroid || contentUri.isEmpty) return false;
    try {
      return await _channel.invokeMethod<bool>('writeBackUri', {
            'path': localPath,
            'uri': contentUri,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _dispatch(
    AppController app,
    List<ExternalOpenRequest> requests,
  ) async {
    if (requests.isEmpty) return;
    for (final req in requests) {
      if (req.migratedFrom != null && req.migratedFrom!.isNotEmpty) {
        await app.relocateRecent(req.migratedFrom!, req.path);
      }
      if (req.writableUri != null && req.writableUri!.isNotEmpty) {
        app.files.registerWritableContentUri(req.path, req.writableUri);
      }
    }
    final hasDeepLink = requests.any(
      (r) =>
          r.page != null ||
          (r.quote != null && r.quote!.trim().isNotEmpty) ||
          r.paperbaseMarks.isNotEmpty ||
          r.reloadIfOpen,
    );
    if (!hasDeepLink) {
      await app.openExternalPaths([for (final r in requests) r.path]);
    } else {
      await app.openExternalRequests([
        for (final r in requests)
          ExternalOpenRequest(
            path: r.path,
            page: r.page,
            quote: r.quote,
            paperbaseMarks: r.paperbaseMarks,
            reloadIfOpen: r.reloadIfOpen,
          ),
      ]);
    }
  }

  static Future<void> attach(AppController app, List<String> args) async {
    app.files.contentUriWriter = writeBackContentUri;

    final startupRequests = parseCliArgs(args);
    if (startupRequests.isNotEmpty) {
      await _dispatch(app, startupRequests);
    }
    if (!Platform.isAndroid && !Platform.isWindows && !Platform.isMacOS) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openFile') {
        final req = _fromChannelPayload(call.arguments);
        if (req != null) {
          await _dispatch(app, [req]);
        }
      } else if (call.method == 'openFiles' && call.arguments is List) {
        final reqs = [
          for (final item in call.arguments as List) ?_fromChannelPayload(item),
        ];
        if (reqs.isNotEmpty) await _dispatch(app, reqs);
      }
      return null;
    });
    try {
      final initial = await _channel.invokeMethod<String>('getInitialFile');
      final req = _fromChannelPayload(initial);
      if (req != null) {
        await _dispatch(app, [req]);
      }
    } catch (_) {}
  }
}
