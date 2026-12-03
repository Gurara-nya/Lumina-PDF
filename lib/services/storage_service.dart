import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../design/colors.dart';
import '../models/document_session.dart';
import '../models/preferences.dart';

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

  static String docKey(String filePath) =>
      sha256.convert(utf8.encode(p.normalize(filePath).toLowerCase())).toString();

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
    try {
      final base = await _baseDir();
      final file = File(p.join(base.path, 'recent_documents.json'));
      if (!await file.exists()) return [];
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return [];
      return raw.whereType<Map<String, dynamic>>().map(RecentDocument.fromJson).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveRecentDocuments(List<RecentDocument> docs) {
    final text = const JsonEncoder.withIndent('  ').convert(docs.map((e) => e.toJson()).toList());
    return _serial('recents', () async {
      final base = await _baseDir();
      await _replace(File(p.join(base.path, 'recent_documents.json')), text);
    });
  }

  /// Saves of one file run one after another, in the order they were asked
  /// for: each takes its content when called and joins the queue before any
  /// await, so an older version can never land after a newer one, and two
  /// writes never share the temporary file.
  final _writes = <String, Future<void>>{};

  Future<void> _serial(String key, Future<void> Function() write) {
    final next = (_writes[key] ?? Future<void>.value()).catchError((Object _) {}).then((_) => write());
    _writes[key] = next;
    next.whenComplete(() {
      if (identical(_writes[key], next)) _writes.remove(key);
    }).ignore();
    return next;
  }

  /// Replaces [file] with [text] in one step: an exit or a crash mid-write
  /// leaves the previous version, never half a file (an unreadable library
  /// list would come back empty).
  static Future<void> _replace(File file, String text) async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(file.path);
  }

  Future<DocumentAnnotationBundle?> loadBundleOrNull(String filePath) async {
    try {
      final dir = await subDir('annotations');
      final file = File(p.join(dir.path, '${docKey(filePath)}.json'));
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      final source = file.path;
      if (stat.size >= 128 * 1024) {
        // Large sidecars are decoded off the UI isolate, which also encodes
        // each annotation once so later saves only encode what changed.
        final decoded = await Isolate.run(() => _decodeWithEncodings(File(source).readAsStringSync()));
        if (decoded == null) return null;
        final (bundle, encodings) = decoded;
        for (var i = 0; i < encodings.length; i++) {
          DocumentAnnotationBundle.remember(bundle.annotations[i], encodings[i]);
        }
        return bundle;
      }
      return _decodeBundle(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  static DocumentAnnotationBundle? _decodeBundle(String text) {
    final content = jsonDecode(text);
    return content is Map<String, dynamic> ? DocumentAnnotationBundle.fromJson(content) : null;
  }

  static (DocumentAnnotationBundle, List<String>)? _decodeWithEncodings(String text) {
    final bundle = _decodeBundle(text);
    if (bundle == null) return null;
    return (bundle, [for (final a in bundle.annotations) jsonEncode(a.toJson())]);
  }

  Future<DocumentAnnotationBundle> loadBundle(String filePath) async =>
      await loadBundleOrNull(filePath) ?? DocumentAnnotationBundle.empty();

  Future<void> saveBundle(String filePath, DocumentAnnotationBundle bundle) {
    final key = docKey(filePath);
    final text = bundle.encode();
    return _serial('bundle $key', () async {
      final dir = await subDir('annotations');
      await _replace(File(p.join(dir.path, '$key.json')), text);
    });
  }
}
