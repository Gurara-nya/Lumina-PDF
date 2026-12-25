import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/translation.dart';
import '../services/secret_store.dart';
import '../services/translation_service.dart';

/// Persistence for translation: settings and window layout in preferences,
/// the API key in a [SecretStore].
class TranslationStore {
  TranslationStore({SecretStore? secrets}) : _secrets = secrets ?? SecretStore();

  final SecretStore _secrets;

  static const _kBaseUrl = 'lumina_tr_base_url';
  static const _kModel = 'lumina_tr_model';
  static const _kTarget = 'lumina_tr_target';
  static const _kSecondary = 'lumina_tr_secondary';
  static const _kAuto = 'lumina_tr_auto';
  static const _kProxyMode = 'lumina_tr_proxy_mode';
  static const _kProxy = 'lumina_tr_proxy';
  static const _kPinned = 'lumina_tr_pinned';
  static const _kDock = 'lumina_tr_dock';
  static const _kAlignX = 'lumina_tr_align_x';
  static const _kAlignY = 'lumina_tr_align_y';
  static const _kWidth = 'lumina_tr_width';
  static const _kHeight = 'lumina_tr_height';
  static const _kDockExtent = 'lumina_tr_dock_extent';
  static const _kInstructions = 'lumina_tr_instructions';
  static const _kGlossary = 'lumina_tr_glossary';
  static const _secretName = 'translation_api_key';

  Future<(TranslationSettings, TranslationLayout)> load() async {
    final prefs = await SharedPreferences.getInstance();
    const d = TranslationSettings();
    final settings = TranslationSettings(
      baseUrl: prefs.getString(_kBaseUrl) ?? d.baseUrl,
      model: prefs.getString(_kModel) ?? d.model,
      target: TranslationLanguage.fromName(prefs.getString(_kTarget), d.target),
      secondary: TranslationLanguage.fromName(prefs.getString(_kSecondary), d.secondary),
      autoTranslate: prefs.getBool(_kAuto) ?? d.autoTranslate,
      proxyMode: TranslationProxyMode.fromName(prefs.getString(_kProxyMode)),
      proxy: prefs.getString(_kProxy) ?? '',
      instructions: prefs.getString(_kInstructions) ?? '',
      glossary: _decodeGlossary(prefs.getString(_kGlossary)),
    );
    final x = prefs.getDouble(_kAlignX), y = prefs.getDouble(_kAlignY);
    final layout = TranslationLayout(
      pinned: prefs.getBool(_kPinned) ?? false,
      dock: TranslationDock.fromName(prefs.getString(_kDock)),
      alignment: x == null || y == null ? null : Alignment(x.clamp(-1.0, 1.0), y.clamp(-1.0, 1.0)),
      width: prefs.getDouble(_kWidth) ?? TranslationLayout.defaultWidth,
      height: prefs.getDouble(_kHeight) ?? TranslationLayout.defaultHeight,
      dockExtent: prefs.getDouble(_kDockExtent) ?? TranslationLayout.defaultDockExtent,
    );
    return (settings, layout);
  }

  static List<GlossaryEntry> _decodeGlossary(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return const [];
      return [for (final item in list) ?GlossaryEntry.fromJson(item)];
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveSettings(TranslationSettings s) async {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      prefs.setString(_kBaseUrl, s.baseUrl),
      prefs.setString(_kModel, s.model),
      prefs.setString(_kTarget, s.target.name),
      prefs.setString(_kSecondary, s.secondary.name),
      prefs.setBool(_kAuto, s.autoTranslate),
      prefs.setString(_kProxyMode, s.proxyMode.name),
      prefs.setString(_kProxy, s.proxy),
      prefs.setString(_kInstructions, s.instructions),
      prefs.setString(_kGlossary, jsonEncode([for (final e in s.glossary) e.toJson()])),
    ]);
  }

  Future<void> saveLayout(TranslationLayout l) async {
    final prefs = await SharedPreferences.getInstance();
    final a = l.alignment;
    await Future.wait([
      prefs.setBool(_kPinned, l.pinned),
      prefs.setString(_kDock, l.dock.name),
      if (a == null) prefs.remove(_kAlignX) else prefs.setDouble(_kAlignX, a.x),
      if (a == null) prefs.remove(_kAlignY) else prefs.setDouble(_kAlignY, a.y),
      prefs.setDouble(_kWidth, l.width),
      prefs.setDouble(_kHeight, l.height),
      prefs.setDouble(_kDockExtent, l.dockExtent),
    ]);
  }

  Future<String?> readKey() => _secrets.read(_secretName);

  Future<void> writeKey(String key) => _secrets.write(_secretName, key);
}

/// Translation for the readers: what to call, the passage on show, and where
/// the translation window sits.
///
/// Listeners of the controller itself hear about settings and the key; the
/// window listens to [job], [open] and [layout] separately, so streaming text
/// never rebuilds a reader.
class TranslationController extends ChangeNotifier {
  TranslationController({TranslationStore? store, Translator? translator})
    : _store = store ?? TranslationStore(),
      translator = translator ?? OpenAiTranslator();

  final TranslationStore _store;
  final Translator translator;

  /// Longest passage sent in one request.
  static const maxChars = 4000;
  static const _cacheSize = 80;

  TranslationSettings _settings = const TranslationSettings();
  String _apiKey = '';
  bool _loaded = false;

  /// The passage on show, updated as its translation streams in.
  final ValueNotifier<TranslationJob> job = ValueNotifier(TranslationJob.idle);

  /// Whether a reader shows the translation window.
  final ValueNotifier<bool> open = ValueNotifier(false);
  final ValueNotifier<TranslationLayout> layout = ValueNotifier(const TranslationLayout());

  final _cache = <String, String>{};
  StreamSubscription<String>? _running;
  Timer? _layoutSave;
  int _generation = 0;

  TranslationSettings get settings => _settings;
  bool get loaded => _loaded;
  bool get hasKey => _apiKey.trim().isNotEmpty;

  /// The key with all but its ends hidden, for settings.
  String get maskedKey {
    final k = _apiKey.trim();
    if (k.isEmpty) return '';
    if (k.length <= 10) return '••••••';
    return '${k.substring(0, 5)}••••${k.substring(k.length - 4)}';
  }

  TranslationEndpoint get endpoint => TranslationEndpoint.of(_settings, _apiKey);

  Future<void> load() async {
    try {
      final (settings, saved) = await _store.load();
      _settings = settings;
      layout.value = saved;
    } catch (_) {}
    try {
      _apiKey = await _store.readKey() ?? '';
    } catch (_) {
      _apiKey = '';
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> updateSettings(TranslationSettings Function(TranslationSettings s) update) async {
    final next = update(_settings);
    if (next == _settings) return;
    final endpointChanged =
        next.effectiveModel != _settings.effectiveModel || next.effectiveBaseUrl != _settings.effectiveBaseUrl;
    _settings = next;
    if (endpointChanged) _cache.clear();
    notifyListeners();
    try {
      await _store.saveSettings(next);
    } catch (_) {}
  }

  Future<void> setApiKey(String key) async {
    final trimmed = key.trim();
    if (trimmed == _apiKey) return;
    _apiKey = trimmed;
    _cache.clear();
    final failed = job.value.phase == TranslationPhase.failed;
    notifyListeners();
    await _store.writeKey(trimmed);
    // A passage that failed for want of a key is retried with the new one.
    if (failed && hasKey && job.value.source.isNotEmpty) retry();
  }

  // ------------------------------------------------------------ the window

  void show() => open.value = true;

  void hide() {
    open.value = false;
    cancel();
  }

  void updateLayout(TranslationLayout Function(TranslationLayout l) update) {
    final next = update(layout.value);
    if (next == layout.value) return;
    layout.value = next;
    _layoutSave?.cancel();
    _layoutSave = Timer(
      const Duration(milliseconds: 400),
      () => unawaited(_store.saveLayout(next).catchError((Object _) {})),
    );
  }

  void togglePinned() => updateLayout((l) => l.copyWith(pinned: !l.pinned));

  void dockTo(TranslationDock dock) =>
      updateLayout((l) => l.copyWith(dock: dock, pinned: dock.docked ? true : l.pinned));

  // ----------------------------------------------------------- translating

  /// Makes PDF text read as prose: words hyphenated across lines are joined,
  /// line breaks inside paragraphs removed (without a space between Chinese
  /// or Japanese characters), blank lines kept as paragraph breaks.
  static String normalize(String text) {
    var t = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').replaceAll('­', '');
    t = t.replaceAllMapped(RegExp(r'([A-Za-z])-\n\s*([a-z])'), (m) => '${m[1]}${m[2]}');
    final paragraphs = t.split(RegExp(r'\n\s*\n'));
    final cjk = RegExp(r'[　-ヿ㐀-鿿가-힯＀-￯]');
    final joined = <String>[];
    for (final paragraph in paragraphs) {
      final lines = [
        for (final line in paragraph.split('\n'))
          if (line.trim().isNotEmpty) line.trim().replaceAll(RegExp(r'[ \t ]+'), ' '),
      ];
      if (lines.isEmpty) continue;
      final buffer = StringBuffer(lines.first);
      var last = lines.first[lines.first.length - 1];
      for (final line in lines.skip(1)) {
        if (!(cjk.hasMatch(last) && cjk.hasMatch(line[0]))) buffer.write(' ');
        buffer.write(line);
        last = line[line.length - 1];
      }
      joined.add(buffer.toString());
    }
    return joined.join('\n\n').trim();
  }

  String _cacheKey(String text, TranslationLanguage target, List<GlossaryEntry> terms) =>
      '${_settings.effectiveBaseUrl}|${_settings.effectiveModel}|${target.name}|${_settings.secondary.name}|'
      '${_settings.instructions.trim().hashCode}|${Object.hashAll(terms)}|$text';

  /// Translates [text] (as selected in a PDF) and shows it. The same passage
  /// again is left alone unless [force]d; a new one abandons the last.
  void translate(String text, {bool force = false}) {
    var source = normalize(text);
    if (source.isEmpty) return;
    final truncated = source.length > maxChars;
    if (truncated) source = source.substring(0, maxChars);
    final target = _settings.targetFor(source);
    final current = job.value;
    if (!force &&
        current.source == source &&
        current.target == target &&
        current.phase != TranslationPhase.failed &&
        listEquals(current.terms, _settings.termsIn(source))) {
      return;
    }
    cancel();
    final generation = ++_generation;
    if (!hasKey) {
      job.value = TranslationJob(
        source: source,
        target: target,
        phase: TranslationPhase.failed,
        truncated: truncated,
        error: '填写 OpenAI API Key 后即可翻译',
      );
      return;
    }
    final terms = _settings.termsIn(source);
    final key = _cacheKey(source, target, terms);
    final cached = force ? null : _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      job.value = TranslationJob(
        source: source,
        target: target,
        phase: TranslationPhase.done,
        result: cached,
        truncated: truncated,
        fromCache: true,
        terms: terms,
      );
      return;
    }
    job.value = TranslationJob(source: source, target: target, truncated: truncated, terms: terms);
    final buffer = StringBuffer();
    final request = TranslationRequest(
      text: source,
      target: target,
      secondary: _settings.secondary,
      instructions: _settings.instructions,
      terms: terms,
    );
    var deltaFlushScheduled = false;
    var settledLength = -1;
    void flushStreamed() {
      if (!deltaFlushScheduled || generation != _generation) return;
      if (buffer.length != settledLength) {
        settledLength = buffer.length;
        scheduleMicrotask(flushStreamed);
        return;
      }
      deltaFlushScheduled = false;
      job.value = job.value.copyWith(phase: TranslationPhase.streaming, result: buffer.toString());
    }

    _running = translator
        .translate(request, endpoint)
        .listen(
          (delta) {
            if (generation != _generation) return;
            buffer.write(delta);
            // Coalesce multi-delta SSE chunks arriving in the same microtask
            // burst into one String allocation and one ValueNotifier emission.
            if (!deltaFlushScheduled) {
              deltaFlushScheduled = true;
              settledLength = -1;
              scheduleMicrotask(flushStreamed);
            }
          },
          onError: (Object e) {
            deltaFlushScheduled = false;
            if (generation != _generation) return;
            _running = null;
            final failure = e is TranslationException ? e : OpenAiTranslator.describe(e, endpoint);
            job.value = job.value.copyWith(
              phase: TranslationPhase.failed,
              error: failure.message,
              errorDetail: failure.detail,
            );
          },
          onDone: () {
            deltaFlushScheduled = false;
            if (generation != _generation) return;
            _running = null;
            final result = buffer.toString().trim();
            if (result.isEmpty) {
              if (job.value.phase != TranslationPhase.failed) {
                job.value = job.value.copyWith(phase: TranslationPhase.failed, error: '翻译服务没有返回内容');
              }
              return;
            }
            _cache[key] = result;
            while (_cache.length > _cacheSize) {
              _cache.remove(_cache.keys.first);
            }
            job.value = job.value.copyWith(phase: TranslationPhase.done, result: result);
          },
          cancelOnError: true,
        );
  }

  /// Adds or replaces a term (matched without regard to case).
  Future<void> addTerm(GlossaryEntry entry) async {
    if (!entry.isValid) return;
    final term = entry.term.trim().toLowerCase();
    await updateSettings(
      (s) => s.copyWith(
        glossary: [
          for (final e in s.glossary)
            if (e.term.trim().toLowerCase() != term) e,
          GlossaryEntry(entry.term.trim(), entry.translation.trim()),
        ],
      ),
    );
  }

  /// Translates the passage on show again, skipping the cache.
  void retry() {
    final current = job.value;
    if (current.source.isEmpty) return;
    translate(current.source, force: true);
  }

  /// Abandons a translation under way, keeping what has arrived.
  void cancel() {
    _generation++;
    final running = _running;
    _running = null;
    if (running != null) {
      unawaited(running.cancel());
      final current = job.value;
      if (current.busy) {
        job.value = current.result.isEmpty ? TranslationJob.idle : current.copyWith(phase: TranslationPhase.done);
      }
    }
  }

  /// Models offered at [at] (the saved endpoint by default).
  Future<List<String>> listModels([TranslationEndpoint? at]) => translator.listModels(at ?? endpoint);

  /// Sends a one-word request to [at] (the saved endpoint by default). Null
  /// when it worked.
  Future<TranslationException?> testConnection([TranslationEndpoint? at]) async {
    final target = at ?? endpoint;
    try {
      final text = await translator
          .translate(
            const TranslationRequest(
              text: 'Hello',
              target: TranslationLanguage.zhHans,
              secondary: TranslationLanguage.en,
            ),
            target,
          )
          .join()
          .timeout(const Duration(seconds: 60));
      return text.trim().isEmpty ? const TranslationException(TranslationFailure.badResponse, '翻译服务没有返回内容') : null;
    } catch (e) {
      return e is TranslationException ? e : OpenAiTranslator.describe(e, target);
    }
  }

  @override
  void dispose() {
    _layoutSave?.cancel();
    unawaited(_running?.cancel());
    job.dispose();
    open.dispose();
    layout.dispose();
    super.dispose();
  }
}
