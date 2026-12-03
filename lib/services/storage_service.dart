import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../design/colors.dart';
import '../models/document_session.dart';
import '../models/preferences.dart';

enum BundleLoadStatus { missing, valid, partial, recovered, corrupt }

typedef BundleRead = ({BundleLoadStatus status, DocumentAnnotationBundle? bundle});

/// Local persistence: preferences, the library, per-document sidecars and
/// reading activity.
class StorageService {
  static const _kSeedColor = 'lumina_seed_color';
  static const _kLegacySeed = 'lumina_seed';
  static const _kColorStyle = 'lumina_color_style';
  static const _kThemeMode = 'lumina_theme_mode';
  static const _kPureBlack = 'lumina_pure_black';
  static const _kGlass = 'lumina_blur_level';
  static const _kRefraction = 'lumina_refraction';
  static const _kReadingColorMode = 'lumina_reading_color_mode';
  static const _kLayout = 'lumina_layout_mode';
  static const _kAuthor = 'lumina_author';
  static const _kAutoSave = 'lumina_auto_save_pdf';
  static const _kMdContext = 'lumina_md_context';
  static const _kAutoHide = 'lumina_auto_hide_hud';
  static const _kMouseScrollSpeed = 'lumina_mouse_scroll_speed';
  static const _kLibrarySort = 'lumina_library_sort';
  static const _kLibraryGrid = 'lumina_library_grid';
  static const _kActivity = 'lumina_reading_activity';

  static const _legacySeeds = <String, int>{
    'azure': 0xFF2563EB,
    'iris': 0xFF6D4AFF,
    'sage': 0xFF237A57,
    'terracotta': 0xFFC8553D,
    'amber': 0xFFC57B14,
    'graphite': 0xFF475569,
  };

  Future<Directory> _baseDir() async {
    final dir = await getApplicationSupportDirectory();
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> subDir(String name) async {
    final base = await _baseDir();
    final dir = Directory(p.join(base.path, name));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static String docKey(String filePath) {
    final name = p.normalize(filePath);
    return _hashPath(Platform.isWindows ? name.toLowerCase() : name);
  }

  static String _hashPath(String name) => sha256.convert(utf8.encode(name)).toString();
  static String _legacyKey(String path) => _hashPath(p.normalize(path).toLowerCase());

  Future<AppPreferences> loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    var seed = prefs.getInt(_kSeedColor);
    seed ??= _legacySeeds[prefs.getString(_kLegacySeed)];
    final mode = switch (prefs.getString(_kThemeMode)) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    return AppPreferences(
      seed: Color(seed ?? 0xFF007AFF),
      colorStyle: ColorStyle.fromName(prefs.getString(_kColorStyle)),
      themeMode: mode,
      pureBlack: prefs.getBool(_kPureBlack) ?? false,
      glass: GlassIntensity.fromName(prefs.getString(_kGlass)),
      refraction: prefs.getBool(_kRefraction) ?? true,
      readingColorMode: ReadingColorMode.fromName(prefs.getString(_kReadingColorMode)),
      layoutMode: PdfViewLayoutMode.tryName(prefs.getString(_kLayout)) ?? PdfViewLayoutMode.continuous,
      author: prefs.getString(_kAuthor) ?? '',
      autoSaveToPdf: prefs.getBool(_kAutoSave) ?? true,
      mdIncludeContext: prefs.getBool(_kMdContext) ?? true,
      autoHideHud: prefs.getBool(_kAutoHide) ?? true,
      mouseScrollSpeed: (prefs.getDouble(_kMouseScrollSpeed) ?? 1.0)
          .clamp(AppPreferences.minMouseScrollSpeed, AppPreferences.maxMouseScrollSpeed)
          .toDouble(),
      librarySort: LibrarySort.fromName(prefs.getString(_kLibrarySort)),
      libraryGrid: prefs.getBool(_kLibraryGrid) ?? true,
    );
  }

  Future<void> savePreferences(AppPreferences v) async {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      prefs.setInt(_kSeedColor, v.seed.toARGB32()),
      prefs.setString(_kColorStyle, v.colorStyle.name),
      prefs.setString(_kThemeMode, v.themeMode.name),
      prefs.setBool(_kPureBlack, v.pureBlack),
      prefs.setString(_kGlass, v.glass.name),
      prefs.setBool(_kRefraction, v.refraction),
      prefs.setString(_kReadingColorMode, v.readingColorMode.name),
      prefs.setString(_kLayout, v.layoutMode.name),
      prefs.setString(_kAuthor, v.author),
      prefs.setBool(_kAutoSave, v.autoSaveToPdf),
      prefs.setBool(_kMdContext, v.mdIncludeContext),
      prefs.setBool(_kAutoHide, v.autoHideHud),
      prefs.setDouble(_kMouseScrollSpeed, v.mouseScrollSpeed),
      prefs.setString(_kLibrarySort, v.librarySort.name),
      prefs.setBool(_kLibraryGrid, v.libraryGrid),
    ]);
  }

  /// Pages turned per day, keyed `yyyy-mm-dd`.
  Future<Map<String, int>> loadActivity() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kActivity);
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map<String, dynamic>).map((k, v) => MapEntry(k, (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  Future<void> saveActivity(Map<String, int> activity) async {
    final prefs = await SharedPreferences.getInstance();
    final keys = activity.keys.toList()..sort();
    final trimmed = {for (final k in keys.skip(keys.length > 60 ? keys.length - 60 : 0)) k: activity[k]!};
    await prefs.setString(_kActivity, jsonEncode(trimmed));
  }

  Future<List<RecentDocument>> loadRecentDocuments() async {
    final base = await _baseDir();
    final primary = File(p.join(base.path, 'recent_documents.json'));
    for (final file in [primary, File('${primary.path}.bak')]) {
      if (!await file.exists()) continue;
      final bytes = await file.readAsBytes();
      try {
        return _decodeRecents(bytes);
      } on Object {
        if (file == primary) await _atomicBytes(File('${file.path}.corrupt.bak'), bytes);
      }
    }
    return [];
  }

  static List<RecentDocument> _decodeRecents(List<int> bytes) {
    final raw = jsonDecode(utf8.decode(bytes)) as List;
    return [for (final row in raw) RecentDocument.fromJson(row as Map<String, dynamic>)];
  }

  Future<void> saveRecentDocuments(List<RecentDocument> docs) {
    final text = const JsonEncoder.withIndent('  ').convert(docs.map((e) => e.toJson()).toList());
    return _serial(['recents'], () async {
      final base = await _baseDir();
      await _replace(File(p.join(base.path, 'recent_documents.json')), text, recents: true);
    });
  }

  // Reserve all affected keys before the first await, including both ends of a move.
  final _writes = <String, Future<void>>{};

  Future<T> _serial<T>(Iterable<String> keys, Future<T> Function() action) {
    final ids = keys.toSet();
    final earlier = [for (final id in ids) ?_writes[id]];
    final result = Future.wait(earlier).then((_) => action());
    late final Future<void> tail;
    tail = result.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      for (final id in ids) {
        if (identical(_writes[id], tail)) _writes.remove(id);
      }
    });
    for (final id in ids) { _writes[id] = tail; }
    return result;
  }

  static Future<void> _atomicBytes(File file, List<int> bytes) async {
    final temp = File('${file.path}.${const Uuid().v4()}.tmp');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      for (var attempt = 0; ; attempt++) {
        try {
          await temp.rename(file.path);
          return;
        } on FileSystemException {
          if (!Platform.isWindows || attempt == 3) rethrow;
          await Future<void>.delayed(Duration(milliseconds: 20 << attempt));
        }
      }
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  static Future<void> _replace(File file, String text, {bool recents = false}) async {
    if (await file.exists()) {
      final old = await file.readAsBytes();
      final valid = await Isolate.run(() {
        try {
          if (recents) {
            _decodeRecents(old);
            return true;
          }
          return _decodeBundle(old).status == BundleLoadStatus.valid;
        } on Object {
          return false;
        }
      });
      await _atomicBytes(File('${file.path}${valid ? '.bak' : '.corrupt.bak'}'), old);
    }
    await _atomicBytes(file, utf8.encode(text));
  }

  static BundleRead _decodeBundle(List<int> bytes) {
    final raw = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (!raw.containsKey('annotations') && !raw.containsKey('bookmarks') && !raw.containsKey('lastPage')) {
      throw const FormatException('Invalid sidecar');
    }
    final bundle = DocumentAnnotationBundle.fromJson(raw);
    final partial = bundle.annotations.length != ((raw['annotations'] as List?)?.length ?? 0) ||
        bundle.bookmarks.length != ((raw['bookmarks'] as List?)?.length ?? 0);
    return (status: partial ? BundleLoadStatus.partial : BundleLoadStatus.valid, bundle: bundle);
  }

  Future<File> _bundleFile(String path) async {
    final dir = await subDir('annotations');
    return File(p.join(dir.path, '${docKey(path)}.json'));
  }

  static const _suffixes = ['', '.bak', '.corrupt.bak'];

  static Future<bool> _hasBundleFiles(File file) async {
    for (final suffix in _suffixes) {
      if (await File('${file.path}$suffix').exists()) return true;
    }
    return false;
  }

  static Future<String?> _legacyOwner(List<int> bytes) => Isolate.run(
    () => (jsonDecode(utf8.decode(bytes)) as Map)['sourcePath'] as String?,
  );

  // Keep the worker entry in a static scope: the caller is inside a storage
  // queue whose captured Futures cannot cross an isolate boundary.
  static Future<(BundleRead?, List<String>)> _decodeLarge(List<int> bytes) => Isolate.run(() {
    final read = _tryDecode(bytes);
    final encodings = <String>[];
    final bundle = read?.bundle;
    if (bundle != null) {
      for (final annotation in bundle.annotations) {
        encodings.add(jsonEncode(annotation.toJson()));
      }
    }
    return (read, encodings);
  });

  Future<File> _readableFile(String path) async {
    final primary = await _bundleFile(path);
    if (docKey(path) == _legacyKey(path) || await _hasBundleFiles(primary)) return primary;
    final legacy = File(p.join(primary.parent.path, '${_legacyKey(path)}.json'));
    // Current-format files identify their owner. Older lowercase keys on Android
    // have no owner field; never claim one if the lowercase PDF also exists.
    if (await File(p.normalize(path).toLowerCase()).exists()) return primary;
    for (final suffix in ['', '.bak']) {
      final candidate = File('${legacy.path}$suffix');
      if (!await candidate.exists()) continue;
      final bytes = await candidate.readAsBytes();
      try {
        final owner = await _legacyOwner(bytes);
        if (owner != null && !p.equals(owner, path)) return primary;
        break;
      } on Object {
        continue;
      }
    }
    return legacy;
  }

  Future<BundleRead> loadBundleResult(String filePath) =>
      _serial([docKey(filePath), _legacyKey(filePath)], () async {
        final primary = await _readableFile(filePath);
        var status = BundleLoadStatus.missing;
        for (final suffix in ['', '.bak']) {
          final file = File('${primary.path}$suffix');
          if (!await file.exists()) continue;
          final bytes = await file.readAsBytes();
          BundleRead? result;
          if (bytes.length >= 128 * 1024) {
            final decoded = await _decodeLarge(bytes);
            result = decoded.$1;
            final annotations = result?.bundle?.annotations;
            if (annotations != null) {
              for (var i = 0; i < annotations.length; i++) {
                DocumentAnnotationBundle.remember(annotations[i], decoded.$2[i]);
              }
            }
          } else {
            result = _tryDecode(bytes);
          }
          if (suffix.isEmpty && result?.status != BundleLoadStatus.valid) {
            await _atomicBytes(File('${primary.path}.corrupt.bak'), bytes);
          }
          if (result != null) {
            return suffix.isEmpty ? result : (status: BundleLoadStatus.recovered, bundle: result.bundle);
          }
          status = BundleLoadStatus.corrupt;
        }
        return (status: status, bundle: null);
      });

  static BundleRead? _tryDecode(List<int> bytes) {
    try {
      return _decodeBundle(bytes);
    } on Object {
      return null;
    }
  }

  Future<DocumentAnnotationBundle?> loadBundleOrNull(String filePath) async =>
      (await loadBundleResult(filePath)).bundle;

  Future<DocumentAnnotationBundle> loadBundle(String filePath) async =>
      await loadBundleOrNull(filePath) ?? DocumentAnnotationBundle.empty();

  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) {
    final key = docKey(filePath);
    final text = bundle.encode(sourcePath: p.normalize(filePath));
    return _serial([key, _legacyKey(filePath)], () async {
      final source = await _readableFile(filePath);
      final target = await _bundleFile(filePath);
      if (source.path != target.path && !await _copyFamily(source, target)) {
        throw FileSystemException('Sidecar migration conflict', target.path);
      }
      await _replace(target, text);
    });
  }

  // Existing destination files must match, so interrupted migrations can be
  // retried without replacing unrelated annotations already at the new path.
  static Future<bool> _copyFamily(File source, File target) async {
    final members = <(File, File)>[];
    for (final suffix in _suffixes) {
      final from = File('${source.path}$suffix'), to = File('${target.path}$suffix');
      if (await to.exists()) {
        if (!await from.exists() || await sha256.bind(from.openRead()).first != await sha256.bind(to.openRead()).first) {
          return false;
        }
      } else if (await from.exists()) {
        members.add((from, to));
      }
    }
    for (final (from, to) in members) {
      await _atomicBytes(to, await from.readAsBytes());
    }
    return true;
  }

  /// Copies a sidecar and its recovery generations to a new path. Retaining
  /// the source lets a failed library update be retried without losing marks.
  Future<bool> migrateBundle(String oldPath, String newPath) =>
      _serial([docKey(oldPath), _legacyKey(oldPath), docKey(newPath), _legacyKey(newPath)], () async {
        final source = await _readableFile(oldPath), target = await _bundleFile(newPath);
        if (source.path == target.path) return true;
        final alias = await _readableFile(newPath);
        if (alias.path != source.path && alias.path != target.path && await _hasBundleFiles(alias)) return false;
        return _copyFamily(source, target);
      });
}
