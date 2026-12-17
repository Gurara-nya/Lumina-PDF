import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

/// Languages a selection can be translated into.
enum TranslationLanguage {
  zhHans('简体中文', 'Simplified Chinese', '中'),
  zhHant('繁體中文', 'Traditional Chinese', '繁'),
  en('English', 'English', 'EN'),
  ja('日本語', 'Japanese', '日'),
  ko('한국어', 'Korean', '韩'),
  fr('Français', 'French', 'FR'),
  de('Deutsch', 'German', 'DE'),
  es('Español', 'Spanish', 'ES'),
  ru('Русский', 'Russian', 'RU');

  const TranslationLanguage(this.label, this.englishName, this.short);

  /// The language's own name, as pickers show it.
  final String label;

  /// How the prompt names it.
  final String englishName;

  /// A one or two character badge.
  final String short;

  static TranslationLanguage fromName(String? name, TranslationLanguage fallback) =>
      TranslationLanguage.values.firstWhere((l) => l.name == name, orElse: () => fallback);

  /// Whether [text] is evidently written in this language already, judged by
  /// its script. Languages that share the Latin alphabet cannot be told apart
  /// this way and are left to the model.
  bool writes(String text) {
    var han = 0, kana = 0, hangul = 0, cyrillic = 0, latin = 0;
    for (final rune in text.runes) {
      if (rune >= 0x4E00 && rune <= 0x9FFF || rune >= 0x3400 && rune <= 0x4DBF) {
        han++;
      } else if (rune >= 0x3040 && rune <= 0x30FF) {
        kana++;
      } else if (rune >= 0xAC00 && rune <= 0xD7AF || rune >= 0x1100 && rune <= 0x11FF) {
        hangul++;
      } else if (rune >= 0x0400 && rune <= 0x04FF) {
        cyrillic++;
      } else if (rune >= 0x41 && rune <= 0x5A || rune >= 0x61 && rune <= 0x7A || rune >= 0xC0 && rune <= 0x24F) {
        latin++;
      }
    }
    final letters = han + kana + hangul + cyrillic + latin;
    if (letters == 0) return false;
    return switch (this) {
      zhHans || zhHant => kana == 0 && han / letters > .5,
      ja => kana > 0 && (kana + han) / letters > .5,
      ko => hangul / letters > .5,
      ru => cyrillic / letters > .5,
      _ => false,
    };
  }
}

/// How requests reach the translation service.
enum TranslationProxyMode {
  system('跟随系统'),
  direct('直连'),
  custom('自定义');

  const TranslationProxyMode(this.label);
  final String label;

  static TranslationProxyMode fromName(String? name) =>
      TranslationProxyMode.values.firstWhere((m) => m.name == name, orElse: () => TranslationProxyMode.system);
}

/// A professional term and the translation it should always get.
@immutable
class GlossaryEntry {
  const GlossaryEntry(this.term, this.translation);

  /// As it appears in the text, e.g. `refraction`.
  final String term;

  /// What to write for it, e.g. `折射`.
  final String translation;

  bool get isValid => term.trim().isNotEmpty && translation.trim().isNotEmpty;

  static final _latin = RegExp(r'^[\x20-\x7E\u00C0-\u024F]+$');

  /// Whether [text] mentions the term: as a whole word (plurals included)
  /// for words in the Latin alphabet, anywhere for Chinese and Japanese.
  bool appearsIn(String text) {
    final t = term.trim();
    if (t.isEmpty) return false;
    if (!_latin.hasMatch(t)) return text.contains(t);
    return RegExp('(?<![A-Za-z0-9])${RegExp.escape(t)}(?:s|es)?(?![A-Za-z0-9])', caseSensitive: false).hasMatch(text);
  }

  Map<String, String> toJson() => {'term': term, 'translation': translation};

  static GlossaryEntry? fromJson(Object? json) {
    if (json is! Map) return null;
    final term = json['term'], translation = json['translation'];
    if (term is! String || translation is! String) return null;
    return GlossaryEntry(term, translation);
  }

  /// Reads `term = translation` lines (also `->`, `→`, `:`, `：` or a tab).
  static List<GlossaryEntry> parseLines(String text) {
    final out = <GlossaryEntry>[];
    final split = RegExp(r'\s*(?:=|->|→|：|:|\t)\s*');
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final m = split.firstMatch(line);
      if (m == null || m.start == 0) continue;
      final entry = GlossaryEntry(line.substring(0, m.start).trim(), line.substring(m.end).trim());
      if (entry.isValid) out.add(entry);
    }
    return out;
  }

  static String toLines(List<GlossaryEntry> entries) => entries.map((e) => '${e.term} = ${e.translation}').join('\n');

  @override
  bool operator ==(Object other) => other is GlossaryEntry && other.term == term && other.translation == translation;

  @override
  int get hashCode => Object.hash(term, translation);
}

/// A requirement that can be added to the translation requirements with a
/// tap: a tone, a convention, or the field a document belongs to.
enum TranslationPreset {
  academic('学术严谨', '使用严谨的学术书面语，术语采用学科通行译法。'),
  termsWithSource('术语附原文', '专业术语在译文后用括号保留原文，例如：折射（refraction）。'),
  plain('通俗易懂', '译文简洁自然、通俗易懂，避免生硬直译。'),
  keepFormat('保留格式', '保留原文的编号、公式、引用标记与段落划分。'),
  computing('计算机', '文本属于计算机与软件领域，按业界惯用译法翻译。'),
  medicine('医学', '文本属于医学领域，使用规范的医学术语。'),
  law('法律', '文本属于法律领域，用词准确正式，保持条款结构。'),
  finance('金融', '文本属于金融与经济领域，使用规范的金融术语。');

  const TranslationPreset(this.label, this.text);
  final String label;
  final String text;
}

/// Where to send translation requests and what to ask for. The API key is
/// kept apart (see `SecretStore`), never in these preferences.
@immutable
class TranslationSettings {
  const TranslationSettings({
    this.baseUrl = defaultBaseUrl,
    this.model = defaultModel,
    this.target = TranslationLanguage.zhHans,
    this.secondary = TranslationLanguage.en,
    this.autoTranslate = true,
    this.proxyMode = TranslationProxyMode.system,
    this.proxy = '',
    this.instructions = '',
    this.glossary = const [],
  });

  static const defaultBaseUrl = 'https://api.openai.com/v1';

  /// Most terms sent with one passage: only those it mentions are sent.
  static const maxTermsPerRequest = 40;

  /// Fast by default (no reasoning), streams, and is cheap for short passages.
  static const defaultModel = 'gpt-5.4-mini';

  /// An OpenAI-compatible endpoint, up to and including the version segment.
  final String baseUrl;
  final String model;

  /// The language selections are translated into.
  final TranslationLanguage target;

  /// Used instead when a selection is already written in [target].
  final TranslationLanguage secondary;

  /// Translate whatever is selected, opening the window when needed.
  final bool autoTranslate;
  final TranslationProxyMode proxyMode;

  /// `host:port` of an HTTP proxy, used with [TranslationProxyMode.custom].
  final String proxy;

  /// The reader's own requirements for every translation (tone, field,
  /// conventions), in any language.
  final String instructions;

  /// Terms and the translations they must get.
  final List<GlossaryEntry> glossary;

  /// The glossary entries [text] mentions.
  List<GlossaryEntry> termsIn(String text) =>
      glossary.where((e) => e.isValid && e.appearsIn(text)).take(maxTermsPerRequest).toList();

  String get effectiveBaseUrl => baseUrl.trim().isEmpty ? defaultBaseUrl : baseUrl.trim();
  String get effectiveModel => model.trim().isEmpty ? defaultModel : model.trim();

  /// The language [text] should be translated into.
  TranslationLanguage targetFor(String text) => target.writes(text) && secondary != target ? secondary : target;

  TranslationSettings copyWith({
    String? baseUrl,
    String? model,
    TranslationLanguage? target,
    TranslationLanguage? secondary,
    bool? autoTranslate,
    TranslationProxyMode? proxyMode,
    String? proxy,
    String? instructions,
    List<GlossaryEntry>? glossary,
  }) => TranslationSettings(
    baseUrl: baseUrl ?? this.baseUrl,
    model: model ?? this.model,
    target: target ?? this.target,
    secondary: secondary ?? this.secondary,
    autoTranslate: autoTranslate ?? this.autoTranslate,
    proxyMode: proxyMode ?? this.proxyMode,
    proxy: proxy ?? this.proxy,
    instructions: instructions ?? this.instructions,
    glossary: glossary ?? this.glossary,
  );

  @override
  bool operator ==(Object other) =>
      other is TranslationSettings &&
      other.instructions == instructions &&
      listEquals(other.glossary, glossary) &&
      other.baseUrl == baseUrl &&
      other.model == model &&
      other.target == target &&
      other.secondary == secondary &&
      other.autoTranslate == autoTranslate &&
      other.proxyMode == proxyMode &&
      other.proxy == proxy;

  @override
  int get hashCode => Object.hash(
    baseUrl,
    model,
    target,
    secondary,
    autoTranslate,
    proxyMode,
    proxy,
    instructions,
    Object.hashAll(glossary),
  );
}

/// Where the translation window sits in the reader.
enum TranslationDock {
  /// Free over the page, where it was last put (or beside the selection).
  floating,
  left,
  right,

  /// Across the bottom of the reader (phones).
  bottom;

  bool get docked => this != floating;
  bool get side => this == left || this == right;

  static TranslationDock fromName(String? name) =>
      TranslationDock.values.firstWhere((d) => d.name == name, orElse: () => TranslationDock.floating);
}

/// The translation window's place and size, kept between sessions.
@immutable
class TranslationLayout {
  const TranslationLayout({
    this.pinned = false,
    this.dock = TranslationDock.floating,
    this.alignment,
    this.width = defaultWidth,
    this.height = defaultHeight,
    this.dockExtent = defaultDockExtent,
  });

  static const double defaultWidth = 360, defaultHeight = 240, defaultDockExtent = 340;
  static const double minWidth = 260, minHeight = 150, minDockExtent = 240;

  /// Stays open and in place instead of following (and leaving with) the
  /// selection. Docked windows are always pinned.
  final bool pinned;
  final TranslationDock dock;

  /// Where a pinned floating window sits within the free room of the pane
  /// (-1 flush left/top … 1 flush right/bottom), so an edge it was put
  /// against stays its edge when the window is resized. Null until moved.
  final Alignment? alignment;
  final double width, height;

  /// Width of a side dock, height of a bottom dock.
  final double dockExtent;

  bool get stays => pinned || dock.docked;

  TranslationLayout copyWith({
    bool? pinned,
    TranslationDock? dock,
    Alignment? alignment,
    bool clearAlignment = false,
    double? width,
    double? height,
    double? dockExtent,
  }) => TranslationLayout(
    pinned: pinned ?? this.pinned,
    dock: dock ?? this.dock,
    alignment: clearAlignment ? null : alignment ?? this.alignment,
    width: width ?? this.width,
    height: height ?? this.height,
    dockExtent: dockExtent ?? this.dockExtent,
  );

  @override
  bool operator ==(Object other) =>
      other is TranslationLayout &&
      other.pinned == pinned &&
      other.dock == dock &&
      other.alignment == alignment &&
      other.width == width &&
      other.height == height &&
      other.dockExtent == dockExtent;

  @override
  int get hashCode => Object.hash(pinned, dock, alignment, width, height, dockExtent);
}

enum TranslationPhase { idle, waiting, streaming, done, failed }

/// One passage being (or having been) translated.
@immutable
class TranslationJob {
  const TranslationJob({
    required this.source,
    required this.target,
    this.phase = TranslationPhase.waiting,
    this.result = '',
    this.error,
    this.errorDetail,
    this.truncated = false,
    this.fromCache = false,
    this.terms = const [],
  });

  static const idle = TranslationJob(source: '', target: TranslationLanguage.zhHans, phase: TranslationPhase.idle);

  final String source;
  final TranslationLanguage target;
  final TranslationPhase phase;
  final String result;

  /// What went wrong, in words a reader can act on, and the service's own
  /// explanation when it gave one.
  final String? error;
  final String? errorDetail;

  /// Only the beginning of a very long selection was sent.
  final bool truncated;
  final bool fromCache;

  /// Glossary entries the passage mentions, sent with it.
  final List<GlossaryEntry> terms;

  bool get busy => phase == TranslationPhase.waiting || phase == TranslationPhase.streaming;

  TranslationJob copyWith({
    TranslationPhase? phase,
    String? result,
    String? error,
    String? errorDetail,
    bool? fromCache,
  }) => TranslationJob(
    source: source,
    target: target,
    phase: phase ?? this.phase,
    result: result ?? this.result,
    error: error ?? this.error,
    errorDetail: errorDetail ?? this.errorDetail,
    truncated: truncated,
    fromCache: fromCache ?? this.fromCache,
    terms: terms,
  );
}
