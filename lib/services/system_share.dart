import 'dart:io';
import 'dart:ui';

import 'package:share_plus/share_plus.dart';

/// The system share sheet: Android's chooser, or the Windows Share UI
/// (Windows 10 1809 and later; earlier versions can only mail text).
abstract final class SystemShare {
  /// Shares the file at [path]. False when the platform cannot share files
  /// or the share sheet failed to open.
  static Future<bool> file(String path, {required String title, String mimeType = 'application/pdf', Rect? origin}) async {
    if (!await File(path).exists()) return false;
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(path, mimeType: mimeType)],
          title: title,
          subject: title,
          sharePositionOrigin: origin,
        ),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Shares plain text, such as annotations as Markdown for a chat or an AI.
  static Future<bool> text(String text, {required String title, Rect? origin}) async {
    try {
      await SharePlus.instance.share(ShareParams(text: text, title: title, subject: title, sharePositionOrigin: origin));
      return true;
    } catch (_) {
      return false;
    }
  }
}
