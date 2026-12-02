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

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        // Write pending annotations into their PDFs before the window closes.
        await widget.app.flushAll();
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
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
              child: GlassTheme(data: glass, child: child ?? const SizedBox.shrink()),
            );
          },
          home: app.initialized ? WorkspaceShortcuts(app: app, child: RepaintBoundary(child: AppShell(app: app))) : const _Splash(),
        );
      },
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
