import 'package:material_ui/material_ui.dart';

import '../design/colors.dart';
import 'document_session.dart';

/// How strongly glass is rendered.
enum GlassIntensity {
  clear('通透', 0.75),
  standard('标准', 1.0),
  frosted('磨砂', 1.4),
  off('关闭', 1.0);

  const GlassIntensity(this.label, this.intensity);

  final String label;
  final double intensity;

  bool get enabled => this != GlassIntensity.off;

  static GlassIntensity fromName(String? name) => switch (name) {
    // Names stored by earlier versions.
    'subtle' => GlassIntensity.clear,
    'vivid' => GlassIntensity.frosted,
    'solid' => GlassIntensity.off,
    _ => GlassIntensity.values.firstWhere((e) => e.name == name, orElse: () => GlassIntensity.standard),
  };
}

/// Eye-care filters applied to the page bitmap only (annotations keep their
/// true colours).
enum ReadingColorMode {
  original('原色', Icons.wb_sunny_outlined),
  warmPaper('护眼', Icons.auto_stories_outlined),
  darkInvert('夜间', Icons.dark_mode_outlined),
  eInkGray('水墨', Icons.contrast_rounded);

  const ReadingColorMode(this.label, this.icon);

  final String label;
  final IconData icon;

  ColorFilter? get pageColorFilter => switch (this) {
    ReadingColorMode.original => null,
    ReadingColorMode.warmPaper => const ColorFilter.matrix(<double>[
      0.98, 0, 0, 0, 4, //
      0, 0.94, 0, 0, 1, //
      0, 0, 0.82, 0, -4, //
      0, 0, 0, 1, 0, //
    ]),
    ReadingColorMode.darkInvert => const ColorFilter.matrix(<double>[
      -0.84, 0, 0, 0, 240, //
      0, -0.83, 0, 0, 242, //
      0, 0, -0.81, 0, 246, //
      0, 0, 0, 1, 0, //
    ]),
    ReadingColorMode.eInkGray => const ColorFilter.matrix(<double>[
      0.30, 0.59, 0.11, 0, 0, //
      0.30, 0.59, 0.11, 0, 0, //
      0.30, 0.59, 0.11, 0, 0, //
      0, 0, 0, 1, 0, //
    ]),
  };

  /// Swatch shown in pickers.
  Color get swatch => switch (this) {
    ReadingColorMode.original => const Color(0xFFFFFFFF),
    ReadingColorMode.warmPaper => const Color(0xFFF4E9D2),
    ReadingColorMode.darkInvert => const Color(0xFF23262C),
    ReadingColorMode.eInkGray => const Color(0xFFD9DADC),
  };

  Color canvasBackdrop(ColorScheme scheme, Color page) => switch (this) {
    ReadingColorMode.original => page,
    ReadingColorMode.warmPaper => scheme.brightness == Brightness.dark ? const Color(0xFF1E1B16) : const Color(0xFFE9E0CE),
    ReadingColorMode.darkInvert => const Color(0xFF0E1014),
    ReadingColorMode.eInkGray => scheme.brightness == Brightness.dark ? const Color(0xFF18191B) : const Color(0xFFE2E3E5),
  };

  static ReadingColorMode fromName(String? name) =>
      ReadingColorMode.values.firstWhere((e) => e.name == name, orElse: () => ReadingColorMode.original);
}

enum LibrarySort {
  recent('最近阅读'),
  name('名称'),
  progress('阅读进度');

  const LibrarySort(this.label);
  final String label;

  static LibrarySort fromName(String? name) =>
      LibrarySort.values.firstWhere((e) => e.name == name, orElse: () => LibrarySort.recent);
}

enum LibraryFilter {
  all('全部'),
  pinned('置顶'),
  annotated('有批注'),
  reading('在读');

  const LibraryFilter(this.label);
  final String label;
}

@immutable
class AppPreferences {
  const AppPreferences({
    this.seed = const Color(0xFF007AFF),
    this.colorStyle = ColorStyle.vivid,
    this.themeMode = ThemeMode.system,
    this.pureBlack = false,
    this.glass = GlassIntensity.standard,
    this.refraction = true,
    this.readingColorMode = ReadingColorMode.original,
    this.layoutMode = PdfViewLayoutMode.continuous,
    this.author = '',
    this.autoSaveToPdf = true,
    this.mdIncludeContext = true,
    this.autoHideHud = true,
    this.mouseScrollSpeed = 1.0,
    this.librarySort = LibrarySort.recent,
    this.libraryGrid = true,
  });

  static const double minMouseScrollSpeed = 0.3;
  static const double maxMouseScrollSpeed = 5.0;

  final Color seed;
  final ColorStyle colorStyle;
  final ThemeMode themeMode;
  final bool pureBlack;
  final GlassIntensity glass;
  final bool refraction;
  final ReadingColorMode readingColorMode;
  final PdfViewLayoutMode layoutMode;

  /// Author written into PDF annotations (empty → "Lumina").
  final String author;

  /// Writes annotations into the PDF automatically when leaving a document.
  final bool autoSaveToPdf;
  final bool mdIncludeContext;

  /// Hides reader chrome while scrolling on phones.
  final bool autoHideHud;

  /// Multiplier applied to mouse wheel scrolling speed in the PDF reader.
  final double mouseScrollSpeed;
  final LibrarySort librarySort;
  final bool libraryGrid;

  String get effectiveAuthor => author.trim().isEmpty ? 'Lumina' : author.trim();

  AppPreferences copyWith({
    Color? seed,
    ColorStyle? colorStyle,
    ThemeMode? themeMode,
    bool? pureBlack,
    GlassIntensity? glass,
    bool? refraction,
    ReadingColorMode? readingColorMode,
    PdfViewLayoutMode? layoutMode,
    String? author,
    bool? autoSaveToPdf,
    bool? mdIncludeContext,
    bool? autoHideHud,
    double? mouseScrollSpeed,
    LibrarySort? librarySort,
    bool? libraryGrid,
  }) {
    return AppPreferences(
      seed: seed ?? this.seed,
      colorStyle: colorStyle ?? this.colorStyle,
      themeMode: themeMode ?? this.themeMode,
      pureBlack: pureBlack ?? this.pureBlack,
      glass: glass ?? this.glass,
      refraction: refraction ?? this.refraction,
      readingColorMode: readingColorMode ?? this.readingColorMode,
      layoutMode: layoutMode ?? this.layoutMode,
      author: author ?? this.author,
      autoSaveToPdf: autoSaveToPdf ?? this.autoSaveToPdf,
      mdIncludeContext: mdIncludeContext ?? this.mdIncludeContext,
      autoHideHud: autoHideHud ?? this.autoHideHud,
      mouseScrollSpeed: (mouseScrollSpeed ?? this.mouseScrollSpeed)
          .clamp(minMouseScrollSpeed, maxMouseScrollSpeed)
          .toDouble(),
      librarySort: librarySort ?? this.librarySort,
      libraryGrid: libraryGrid ?? this.libraryGrid,
    );
  }
}
