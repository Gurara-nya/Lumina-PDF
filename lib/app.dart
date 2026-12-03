import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'design/colors.dart';
import 'design/glass.dart';
import 'design/shapes.dart';
import 'design/theme.dart';
import 'screens/shell.dart';
import 'state/app_controller.dart';

class LuminaApp extends StatefulWidget {
  const LuminaApp({super.key, required this.app});

  final AppController app;

  @override
  State<LuminaApp> createState() => _LuminaAppState();
}

class _LuminaAppState extends State<LuminaApp> {
  (Color, ColorStyle, bool)? _themeInputs;
  late ThemeData _lightTheme;
  late ThemeData _darkTheme;
  late final AppLifecycleListener _lifecycle;

  /// Shown while closing waits on a slow save.
  final _saving = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        // Everything pending is saved before the window closes. A slow write
        // (a large PDF) shows that it is saving; a stuck one (a file locked by
        // another program) never keeps the window open for long, and its
        // marks are safe in Lumina's own copy either way.
        final hint = Timer(const Duration(milliseconds: 200), () => _saving.value = true);
        try {
          await widget.app.flushAll().timeout(const Duration(seconds: 15));
        } catch (_) {}
        hint.cancel();
        return AppExitResponse.exit;
      },
      // Phones may end a hidden app at any time; desktops hide it when minimised.
      onHide: () => unawaited(widget.app.flushAll()),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _saving.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return ListenableBuilder(
      listenable: app.settings,
      builder: (context, _) {
        final prefs = app.prefs;
        final inputs = (prefs.seed, prefs.colorStyle, prefs.pureBlack);
        if (_themeInputs != inputs) {
          _lightTheme = buildLuminaTheme(seed: prefs.seed, brightness: Brightness.light, style: prefs.colorStyle);
          _darkTheme = buildLuminaTheme(seed: prefs.seed, brightness: Brightness.dark, style: prefs.colorStyle, pureBlack: prefs.pureBlack);
          _themeInputs = inputs;
        }
        return MaterialApp(
          title: 'Lumina PDF',
          debugShowCheckedModeBanner: false,
          themeMode: prefs.themeMode,
          theme: _lightTheme,
          darkTheme: _darkTheme,
          themeAnimationDuration: const Duration(milliseconds: 380),
          themeAnimationCurve: Curves.easeOutCubic,
          scrollBehavior: const _LuminaScrollBehavior(),
          builder: (context, child) {
            final theme = Theme.of(context);
            final dark = theme.brightness == Brightness.dark;
            final glass = GlassThemeData.fromScheme(
              theme.colorScheme,
              opaqueColor: context.colors.floating,
              enabled: prefs.glass.enabled,
              refraction: prefs.refraction,
              intensity: prefs.glass.intensity,
            );
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarContrastEnforced: false,
                statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
                statusBarBrightness: dark ? Brightness.dark : Brightness.light,
                systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
              ),
              child: GlassTheme(
                data: glass,
                child: Stack(
                  children: [
                    Positioned.fill(child: child ?? const SizedBox.shrink()),
                    ValueListenableBuilder<bool>(
                      valueListenable: _saving,
                      builder: (context, saving, _) => saving ? const _SavingOnExit() : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            );
          },
          home: app.initialized ? WorkspaceShortcuts(app: app, child: RepaintBoundary(child: AppShell(app: app))) : const _Splash(),
        );
      },
    );
  }
}

/// Covers the app while closing waits for pending marks to be written.
class _SavingOnExit extends StatelessWidget {
  const _SavingOnExit();

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: .18),
        child: Center(
          child: LiquidGlass(
            borderRadius: 24,
            variant: GlassVariant.thick,
            shadow: GlassShadow.menu,
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const MorphLoader(size: 28),
                const SizedBox(width: 14),
                Text('正在保存批注…', style: context.text.bodyMedium),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const MorphLoader(size: 72, contained: true),
            const SizedBox(height: 18),
            Text('Lumina', style: context.text.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
          ],
        ),
      ),
    );
  }
}

/// Lets mouse and trackpad drag scrollables like touch (lists, sheets).
class _LuminaScrollBehavior extends MaterialScrollBehavior {
  const _LuminaScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.trackpad,
  };
}
