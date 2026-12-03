import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../pdf/pdf_annotations.dart';
import 'annotation.dart';

/// Page layout and scrolling mode inside the reader.
enum PdfViewLayoutMode {
  continuous('连续', Icons.view_agenda_outlined),
  singleSnap('单页', Icons.crop_portrait_rounded),
  dualSpread('双页', Icons.menu_book_outlined),
  horizontal('横向', Icons.view_carousel_outlined);

  const PdfViewLayoutMode(this.label, this.icon);

  final String label;
  final IconData icon;

  static PdfViewLayoutMode? tryName(String? name) {
    for (final m in PdfViewLayoutMode.values) {
      if (m.name == name) return m;
    }
    return null;
  }
}

@immutable
class DocumentBookmark {
  const DocumentBookmark({
    required this.id,
    required this.pageNumber,
    required this.title,
    required this.createdAt,
  });

  final String id;
  final int pageNumber;
  final String title;
  final DateTime createdAt;

  DocumentBookmark copyWith({String? title}) =>
      DocumentBookmark(id: id, pageNumber: pageNumber, title: title ?? this.title, createdAt: createdAt);

  Map<String, dynamic> toJson() => {
    'id': id,
    'pageNumber': pageNumber,
    'title': title,
    'createdAt': createdAt.toIso8601String(),
  };

  factory DocumentBookmark.fromJson(Map<String, dynamic> json) => DocumentBookmark(
    id: json['id'] as String,
    pageNumber: (json['pageNumber'] as num).toInt(),
    title: json['title'] as String? ?? '',
    createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ?? DateTime.now(),
  );
}

/// Sidecar state persisted per PDF (the working copy of annotations, plus
/// view preferences and whether the PDF itself is up to date).
@immutable
class DocumentAnnotationBundle {
  const DocumentAnnotationBundle({
    required this.annotations,
    required this.bookmarks,
    required this.lastPage,
    required this.updatedAt,
    this.embeddedHash,
    this.pdfDirty = false,
    this.detached = false,
    this.layoutMode,
    this.colorMode,
  });

  final List<PdfAnnotation> annotations;
  final List<DocumentBookmark> bookmarks;
  final int lastPage;
  final DateTime updatedAt;

  /// Fingerprint of the annotations last written into / read from the PDF.
  final String? embeddedHash;

  /// Annotations changed since they were last written into the PDF.
  final bool pdfDirty;

  /// The user removed Lumina's annotations from the file; keep them only in
  /// Lumina until they save again.
  final bool detached;
  final String? layoutMode;
  final String? colorMode;

  factory DocumentAnnotationBundle.empty() => DocumentAnnotationBundle(
    annotations: const [],
    bookmarks: const [],
    lastPage: 1,
    updatedAt: DateTime.now(),
  );

  Map<String, dynamic> _header() => {
    'version': 2,
    'lastPage': lastPage,
    'updatedAt': updatedAt.toIso8601String(),
    'bookmarks': bookmarks.map((e) => e.toJson()).toList(),
    if (embeddedHash != null) 'embeddedHash': embeddedHash,
    'pdfDirty': pdfDirty,
    if (detached) 'detached': true,
    if (layoutMode != null) 'layoutMode': layoutMode,
    if (colorMode != null) 'colorMode': colorMode,
  };

  Map<String, dynamic> toJson() => {..._header(), 'annotations': annotations.map((e) => e.toJson()).toList()};

  /// Each annotation's JSON, keyed by the (immutable) annotation itself.
  static final _encoded = Expando<String>('annotation json');

  /// Records [json] as the encoding of [annotation], e.g. one produced while
  /// decoding the sidecar off the UI isolate.
  static void remember(PdfAnnotation annotation, String json) => _encoded[annotation] = json;

  /// The sidecar text, equal in content to `jsonEncode(toJson())`.
  ///
  /// Annotations never change in place (edits create new objects), so every
  /// annotation is encoded once and reused by later saves. A save after adding
  /// one mark then encodes that mark only, instead of every stroke of a heavily
  /// annotated document on the UI isolate.
  String encode({String? sourcePath}) {
    final header = jsonEncode({..._header(), 'sourcePath': ?sourcePath});
    final out = StringBuffer(header.substring(0, header.length - 1))..write(',"annotations":[');
    for (var i = 0; i < annotations.length; i++) {
      final a = annotations[i];
      if (i > 0) out.write(',');
      out.write(_encoded[a] ??= jsonEncode(a.toJson()));
    }
    out.write(']}');
    return out.toString();
  }

  factory DocumentAnnotationBundle.fromJson(Map<String, dynamic> json) {
    List<T> entries<T>(String field, T Function(Map<String, dynamic>) decode) {
      final parsed = <T>[];
      for (final item in json[field] as List<dynamic>? ?? const []) {
        if (item is Map<String, dynamic>) {
          try {
            parsed.add(decode(item));
          } on Object {
            // A malformed record must not discard the other records in this file.
          }
        }
      }
      return parsed;
    }
    return DocumentAnnotationBundle(
      annotations: entries('annotations', PdfAnnotation.fromJson),
      bookmarks: entries('bookmarks', DocumentBookmark.fromJson),
      lastPage: (json['lastPage'] as num?)?.toInt() ?? 1,
      updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '') ?? DateTime.now(),
      embeddedHash: json['embeddedHash'] as String?,
      pdfDirty: json['pdfDirty'] as bool? ?? false,
      detached: json['detached'] as bool? ?? false,
      layoutMode: json['layoutMode'] as String?,
      colorMode: json['colorMode'] as String?,
    );
  }
}

/// Library entry.
@immutable
class RecentDocument {
  const RecentDocument({
    required this.path,
    required this.title,
    required this.lastOpenedAt,
    this.lastPage = 1,
    this.pageCount = 0,
    this.annotationCount = 0,
    this.fileSizeBytes = 0,
    this.pinned = false,
    this.isSample = false,
  });

  final String path;
  final String title;
  final DateTime lastOpenedAt;
  final int lastPage;
  final int pageCount;
  final int annotationCount;
  final int fileSizeBytes;
  final bool pinned;
  final bool isSample;

  double get progress => pageCount > 0 ? (lastPage / pageCount).clamp(0.0, 1.0) : 0.0;
  bool get finished => pageCount > 0 && lastPage >= pageCount;

  RecentDocument copyWith({
    String? path,
    String? title,
    DateTime? lastOpenedAt,
    int? lastPage,
    int? pageCount,
    int? annotationCount,
    int? fileSizeBytes,
    bool? pinned,
    bool? isSample,
  }) {
    return RecentDocument(
      path: path ?? this.path,
      title: title ?? this.title,
      lastOpenedAt: lastOpenedAt ?? this.lastOpenedAt,
      lastPage: lastPage ?? this.lastPage,
      pageCount: pageCount ?? this.pageCount,
      annotationCount: annotationCount ?? this.annotationCount,
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
      pinned: pinned ?? this.pinned,
      isSample: isSample ?? this.isSample,
    );
  }

  Map<String, dynamic> toJson() => {
    'path': path,
    'title': title,
    'lastOpenedAt': lastOpenedAt.toIso8601String(),
    'lastPage': lastPage,
    'pageCount': pageCount,
    'annotationCount': annotationCount,
    'fileSizeBytes': fileSizeBytes,
    'pinned': pinned,
    'isSample': isSample,
  };

  factory RecentDocument.fromJson(Map<String, dynamic> json) => RecentDocument(
    path: json['path'] as String,
    title: json['title'] as String? ?? 'Untitled.pdf',
    lastOpenedAt: DateTime.tryParse(json['lastOpenedAt'] as String? ?? '') ?? DateTime.now(),
    lastPage: (json['lastPage'] as num?)?.toInt() ?? 1,
    pageCount: (json['pageCount'] as num?)?.toInt() ?? 0,
    annotationCount: (json['annotationCount'] as num?)?.toInt() ?? 0,
    fileSizeBytes: (json['fileSizeBytes'] as num?)?.toInt() ?? 0,
    pinned: json['pinned'] as bool? ?? false,
    isSample: json['isSample'] as bool? ?? false,
  );
}

enum TabStatus { preparing, ready, failed }

/// An open document in the workspace.
@immutable
class OpenDocumentTab {
  const OpenDocumentTab({
    required this.id,
    required this.path,
    required this.title,
    this.initialPage = 1,
    this.renderPath,
    this.sourceSignature,
    this.embedded = EmbeddedAnnotations.empty,
    this.initialBundle,
    this.status = TabStatus.preparing,
    this.error,
    this.canWrite = true,
  });

  final String id;

  /// The user's file.
  final String path;
  final String title;
  final int initialPage;

  /// Private copy rendered by PDFium.
  final String? renderPath;
  final String? sourceSignature;
  final EmbeddedAnnotations embedded;
  final DocumentAnnotationBundle? initialBundle;
  final TabStatus status;
  final String? error;

  /// Whether annotations can be written into [path].
  final bool canWrite;

  OpenDocumentTab copyWith({
    String? title,
    String? sourceSignature,
    String? renderPath,
    EmbeddedAnnotations? embedded,
    DocumentAnnotationBundle? initialBundle,
    TabStatus? status,
    String? error,
    bool? canWrite,
    int? initialPage,
  }) {
    return OpenDocumentTab(
      id: id,
      path: path,
      title: title ?? this.title,
      sourceSignature: sourceSignature ?? this.sourceSignature,
      initialPage: initialPage ?? this.initialPage,
      renderPath: renderPath ?? this.renderPath,
      embedded: embedded ?? this.embedded,
      initialBundle: initialBundle ?? this.initialBundle,
      status: status ?? this.status,
      error: error ?? this.error,
      canWrite: canWrite ?? this.canWrite,
    );
  }
}
