import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Platform-idiomatic keyboard shortcut helpers (`⌘` on macOS, `Ctrl` elsewhere).
///
/// Keyed off [ThemeData.platform] so widget tests on any host can exercise
/// macOS `⌘` bindings and labels via
/// `ThemeData.copyWith(platform: TargetPlatform.macOS)`.
abstract final class AppShortcuts {
  static bool isApple(BuildContext context) =>
      Theme.of(context).platform == TargetPlatform.macOS ||
      Theme.of(context).platform == TargetPlatform.iOS;

  /// Formats a primary-modifier shortcut label, e.g. `Ctrl+F` or `⌘F`,
  /// `Ctrl+Shift+M` or `⌘⇧M`.
  static String label(
    BuildContext context,
    String key, {
    bool shift = false,
    bool alt = false,
    bool spaced = false,
  }) {
    if (isApple(context)) {
      final buf = StringBuffer();
      if (alt) buf.write('⌥');
      if (shift) buf.write('⇧');
      buf.write('⌘');
      buf.write(key);
      return buf.toString();
    }
    final sep = spaced ? ' + ' : '+';
    final parts = <String>[
      'Ctrl',
      if (alt) 'Alt',
      if (shift) 'Shift',
      key,
    ];
    return parts.join(sep);
  }

  /// Registers [action] on `Ctrl+<trigger>` (and additionally `⌘+<trigger>`
  /// when running on or simulating macOS).
  static Map<ShortcutActivator, VoidCallback> primary(
    LogicalKeyboardKey trigger,
    VoidCallback action, {
    required bool apple,
    bool shift = false,
  }) => {
    if (apple)
      SingleActivator(trigger, meta: true, shift: shift): action
    else
      SingleActivator(trigger, control: true, shift: shift): action,
  };
}
