import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/colors.dart';
import '../design/fold_layout.dart';
import '../design/motion.dart';
import '../design/navigation.dart';
import '../design/overlays.dart';
import '../design/shortcuts.dart';
import '../design/tokens.dart';
import '../design/transitions.dart';
import '../models/document_session.dart';
import '../state/app_controller.dart';
import 'annotations_screen.dart';
import 'library_screen.dart';
import 'reader_screen.dart';
import 'settings_screen.dart';

const _destinations = [
  NavDestination(icon: Icons.auto_stories_outlined, activeIcon: Icons.auto_stories_rounded, label: '书架'),
  NavDestination(icon: Icons.edit_note_outlined, activeIcon: Icons.edit_note_rounded, label: '批注'),
  NavDestination(icon: Icons.settings_outlined, activeIcon: Icons.settings_rounded, label: '设置'),
];

/// The workspace: shell pages switched by one floating glass dock (the same
/// on desktop and phone, no separate sidebar), and a continuous zoom between
/// the library and full-window readers.
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.app});

  final AppController app;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  AppController get app => widget.app;

  /// Phones: the dock drains into the current tab while content scrolls
  /// down, and pours back out on scrolling up (or a tap).
  bool _dockMinimized = false;
  double _scrollRun = 0;
  ShellPage? _lastPage;

  /// When back was last pressed on the library, arming the next press to exit.
  DateTime? _exitArmed;

  /// Android back outside the reader (which answers its own): the other
  /// pages return to the library, and on the library a second press within
  /// two seconds leaves the app, once everything pending is saved.
  void _onBack() {
    if (app.activeTabId != null) return;
    if (app.page != ShellPage.library) {
      app.showLibrary();
      return;
    }
    final now = DateTime.now();
    final armed = _exitArmed;
    if (armed != null && now.difference(armed) < const Duration(seconds: 2)) {
      _exitArmed = null;
      unawaited(_exit());
      return;
    }
    _exitArmed = now;
    AppToast.show(context, '再按一次返回键退出');
  }

  Future<void> _exit() async {
    try {
      await app.flushAll().timeout(const Duration(seconds: 8));
    } catch (_) {}
    await SystemNavigator.pop();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical || !context.isCompact) return false;
    if (n is ScrollUpdateNotification) {
      final delta = n.scrollDelta ?? 0;
      if (delta.sign != _scrollRun.sign) _scrollRun = 0;
      _scrollRun += delta;
      final atTop = n.metrics.pixels <= n.metrics.minScrollExtent + 24;
      final minimize = atTop ? false : (_scrollRun > 28 ? true : (_scrollRun < -18 ? false : _dockMinimized));
      if (minimize != _dockMinimized) setState(() => _dockMinimized = minimize);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app.workspace,
      builder: (context, _) {
        final showDock = app.activeTabId == null;
        if (_lastPage != app.page) {
          _lastPage = app.page;
          _dockMinimized = false;
          _scrollRun = 0;
        }
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) _onBack();
          },
          child: Scaffold(
            backgroundColor: context.colors.page,
            body: Stack(
              children: [
                Positioned.fill(
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _onScroll,
                    child: RepaintBoundary(child: _WorkspaceStage(app: app)),
                  ),
                ),
                Positioned.fill(
                  child: FoldWorkspace(
                    primary: (context, _) => Align(
                      alignment: Alignment.bottomCenter,
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: showDock ? 1.0 : 0.0, end: showDock ? 1.0 : 0.0),
                        duration: Motion.reduced(context) ? Duration.zero : const Duration(milliseconds: 190),
                        curve: Curves.easeInOut,
                        child: NavigationDock(
                          destinations: _destinations,
                          selectedIndex: app.page.index,
                          onSelected: (i) => app.showPage(ShellPage.values[i]),
                          minimized: _dockMinimized && context.isCompact,
                          onExpand: () => setState(() => _dockMinimized = false),
                        ),
                        builder: (context, t, child) => t <= .001
                            ? const SizedBox.shrink()
                            : IgnorePointer(
                                ignoring: !showDock,
                                child: Opacity(
                                  opacity: t,
                                  child: Transform.translate(offset: Offset(0, 14 * (1 - t)), child: child),
                                ),
                              ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Hosts the shell pages and every open reader (kept alive), animating the
/// reader in from the card it was opened from and back out again.
class _WorkspaceStage extends StatefulWidget {
  const _WorkspaceStage({required this.app});

  final AppController app;

  @override
  State<_WorkspaceStage> createState() => _WorkspaceStageState();
}

class _WorkspaceStageState extends State<_WorkspaceStage> with TickerProviderStateMixin {
  late final AnimationController _t = AnimationController.unbounded(vsync: this, value: widget.app.activeTabId == null ? 0 : 1);

  /// Predictive-back progress shown on the reader (0 = none).
  late final AnimationController _back = AnimationController.unbounded(vsync: this);

  /// Switching from one open document to another (0 → 1).
  late final AnimationController _swap = AnimationController.unbounded(vsync: this, value: 1);
  late final Listenable _motion = Listenable.merge([_t, _back, _swap]);
  String? _leavingTab;
  double _swapDir = 1;
  String? _shownTab;
  Rect? _origin;
  double _lastTarget = 0;
  bool _entering = false;
  final _shelfSnapshot = SnapshotController();

  /// A closing reader shrinks back into its card as a still image: its page
  /// and glass would otherwise be redrawn and re-sampled on every frame.
  final _readerSnapshots = <String, SnapshotController>{};

  SnapshotController _readerSnapshot(String id) => _readerSnapshots.putIfAbsent(id, SnapshotController.new);

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    _shownTab = app.activeTabId;
    _lastTarget = app.activeTabId == null ? 0 : 1;
    app.readerBack.addListener(_onBackGesture);
  }

  void _onBackGesture() {
    final g = app.readerBack;
    final shown = _shownTab;
    if (shown != null && !Motion.reduced(context)) _readerSnapshot(shown).allowSnapshotting = g.active || g.committed;
    if (g.active) {
      _back.value = g.progress;
    } else if (!g.committed && _back.value != 0) {
      _back.animateWith(SpringSimulation(Motion.spatial, _back.value, 0, _back.velocity));
    }
    // On commit the reader closes; the gesture's shrink blends into the
    // container transform as it runs back to the library.
  }

  @override
  void didUpdateWidget(covariant _WorkspaceStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (!mounted) return;
    final active = app.activeTabId;
    final target = active == null ? 0.0 : 1.0;
    final starting = target == 1 && _lastTarget == 0;
    final changing = target != _lastTarget;
    final reduced = Motion.reduced(context);
    _lastTarget = target;
    if (starting) {
      _back.value = 0;
      _origin = _toLocal(app.launchOrigin.value);
      _entering = !reduced;
      _shelfSnapshot.allowSnapshotting = !reduced;
      for (final snapshot in _readerSnapshots.values) {
        snapshot.allowSnapshotting = false;
      }
    }
    if (active != null && active != _shownTab) {
      if (!starting && _shownTab != null && !reduced) {
        final ids = [for (final x in app.openTabs) x.id];
        _leavingTab = _shownTab;
        _swapDir = ids.indexOf(active) >= ids.indexOf(_shownTab!) ? 1 : -1;
        _swap
          ..value = 0
          ..animateTo(1, duration: const Duration(milliseconds: 245), curve: Curves.easeOutCubic).whenComplete(() {
            if (mounted) setState(() => _leavingTab = null);
          });
      }
      _shownTab = active;
    }
    // Document metadata and page statistics can change while opening. Only a
    // navigation change should start or reverse the transition.
    if (!changing) return;
    if (reduced) {
      _entering = false;
      _shelfSnapshot.allowSnapshotting = false;
      _t.value = target;
    } else if (starting) {
      _t.animateTo(1, duration: const Duration(milliseconds: 245), curve: Curves.linear).whenComplete(() {
        if (mounted && _lastTarget == 1) {
          _shelfSnapshot.allowSnapshotting = false;
          setState(() => _entering = false);
        }
      });
    } else {
      _entering = false;
      _shelfSnapshot.allowSnapshotting = false;
      final closing = _shownTab;
      if (closing != null) _readerSnapshot(closing).allowSnapshotting = true;
      _t
          .animateWith(SpringSimulation(SpringDescription.withDampingRatio(mass: 1, stiffness: 340, ratio: 1), _t.value, 0, _t.velocity))
          .whenComplete(() {
            if (closing != null) _readerSnapshots[closing]?.allowSnapshotting = false;
            if (mounted && _lastTarget == 0) setState(() {});
          });
    }
  }

  Rect? _toLocal(Rect? global) {
    if (global == null) return null;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final origin = box.localToGlobal(Offset.zero);
    return global.shift(-origin);
  }

  @override
  void dispose() {
    app.readerBack.removeListener(_onBackGesture);
    _shelfSnapshot.dispose();
    for (final snapshot in _readerSnapshots.values) {
      snapshot.dispose();
    }
    _t.dispose();
    _back.dispose();
    _swap.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tabs = app.openTabs;
    for (final id in _readerSnapshots.keys.where((id) => !tabs.any((tab) => tab.id == id)).toList()) {
      _readerSnapshots.remove(id)!.dispose();
    }
    final home = FoldWorkspace(
      primary: (context, _) => PageDeck(
        index: app.page.index,
        builder: (context, i) => switch (ShellPage.values[i]) {
          ShellPage.library => LibraryScreen(key: const ValueKey('library'), app: app),
          ShellPage.annotations => AnnotationsScreen(key: const ValueKey('annotations'), app: app),
          ShellPage.settings => SettingsScreen(key: const ValueKey('settings'), app: app),
        },
      ),
      companion: (context, _) => app.page == ShellPage.library ? AnnotationsScreen(app: app) : LibraryScreen(app: app),
    );
    // The shelf is stationary during the reader's entrance. Retain its pixels
    // so the covers and their glass are not drawn (and the reader's glass
    // does not re-sample them) on every frame.
    final shelfSurface = SnapshotWidget(controller: _shelfSnapshot, mode: SnapshotMode.permissive, autoresize: true, child: home);
    final readers = {
      for (final tab in tabs)
        tab.id: ReaderScreen(
          key: ValueKey('reader_${tab.id}'),
          tab: tab,
          app: app,
          isActive: app.activeTabId == tab.id,
          entering: _entering && app.activeTabId == tab.id,
          paperEntrance: _entering && app.activeTabId == tab.id ? _t : null,
          launchRect: _origin,
          painting: tab.id == _leavingTab || (tab.id == _shownTab && (app.activeTabId != null || _t.isAnimating || _t.value > .001)),
        ),
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        final full = Offset.zero & constraints.biggest;
        return AnimatedBuilder(
          animation: _motion,
          builder: (context, _) {
            final t = _t.value;
            final readerVisible = t > 0.001 && _shownTab != null && tabs.any((x) => x.id == _shownTab);
            final origin = _origin ?? Rect.fromCenter(center: full.center, width: full.width * 0.86, height: full.height * 0.86);
            final geometry = _entering ? Curves.easeOutCubic.transform(t.clamp(0, 1)) : t.clamp(-.2, 1.2);
            var rect = Rect.lerp(origin, full, geometry)!;
            var radius = (1 - t).clamp(0.0, 1.0) * Corners.xl;
            // Predictive back: shrink towards the far side and round off.
            final b = _back.value.clamp(0.0, 1.0) * t.clamp(0.0, 1.0);
            if (b > 0) {
              final s = 1 - 0.1 * b;
              rect = Rect.fromCenter(
                center: rect.center + Offset(-app.readerBack.edge * 0.03 * full.width * b, 0),
                width: rect.width * s,
                height: rect.height * s,
              );
              radius = math.max(radius, 32 * b);
            }
            final readerCoversShell = readerVisible && t >= 1 && b == 0 && rect == full && radius == 0;
            final behind = _entering ? 0.0 : t.clamp(0.0, 1.0);
            return Stack(
              children: [
                // Shell page: recedes as the reader comes forward. It stays
                // still and is dimmed from above: scaling or fading the page
                // itself would have every glass card on it re-sampled on
                // every frame of the reader closing.
                Positioned.fill(
                  child: Offstage(
                    offstage: readerCoversShell,
                    child: IgnorePointer(
                      ignoring: t > 0.5,
                      child: TickerMode(enabled: t < 0.999, child: shelfSurface),
                    ),
                  ),
                ),
                if (!readerCoversShell && behind > 0)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ColoredBox(
                        // The page colour at 60 %, as the old fade of the
                        // page, then the dimming over it.
                        color: Color.alphaBlend(
                          Colors.black.withValues(alpha: 0.18 * behind),
                          context.colors.page.withValues(alpha: 0.6 * behind),
                        ),
                      ),
                    ),
                  ),
                for (final tab in [...tabs.where((tab) => tab.id != _shownTab), ...tabs.where((tab) => tab.id == _shownTab)])
                  _readerSlot(
                    tab,
                    readers[tab.id]!,
                    visible: readerVisible && (tab.id == _shownTab || (tab.id == _leavingTab && _swap.value < 1)),
                    rect: rect,
                    radius: radius,
                    t: t,
                    full: full,
                    swap: tab.id == _shownTab ? _swap.value : (tab.id == _leavingTab ? -_swap.value : null),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  /// [swap]: for the document coming in, its progress (0 → 1); for the one
  /// leaving, minus its progress; null when not switching.
  Widget _readerSlot(
    OpenDocumentTab tab,
    Widget reader, {
    required bool visible,
    required Rect rect,
    required double radius,
    required double t,
    required Rect full,
    double? swap,
  }) {
    var slotRect = rect;
    var fade = 1.0;
    if (swap != null && _leavingTab != null) {
      final travel = math.min(full.width * 0.035, 34.0);
      if (swap >= 0) {
        slotRect = rect.shift(Offset(_swapDir * (1 - swap) * travel, 0));
        fade = Curves.easeOut.transform(swap.clamp(0.0, 1.0));
      } else {
        // Keep the outgoing page painted under the incoming sheet. Dropping
        // isVisible at selection time would expose the shelf for a frame.
        slotRect = rect;
        fade = 1;
      }
    }
    final scaleX = visible ? slotRect.width / math.max(1, full.width) : 1.0;
    final scaleY = visible ? slotRect.height / math.max(1, full.height) : 1.0;
    final transform = visible
        ? (Matrix4.identity()
            ..translateByDouble(slotRect.left, slotRect.top, 0, 1)
            ..scaleByDouble(scaleX, scaleY, 1, 1))
        : Matrix4.identity();
    // The structure stays identical whether visible or not so readers keep
    // their state (and their loaded PDF) across switches.
    return Positioned.fill(
      key: ValueKey('slot_${tab.id}'),
      child: Offstage(
        offstage: !visible,
        child: TickerMode(
          enabled: visible,
          child: IgnorePointer(
            ignoring: !visible || t < 0.6 || (swap != null && swap < 0),
            child: Transform(
              transform: _entering ? Matrix4.identity() : transform,
              child: ClipRSuperellipse(
                borderRadius: BorderRadius.circular(visible && !_entering ? radius / math.max(0.3, math.min(scaleX, scaleY)) : 0),
                child: Opacity(
                  opacity: visible && !_entering ? Curves.easeOut.transform(t.clamp(0.0, 1.0)) * fade : 1,
                  child: SnapshotWidget(
                    controller: _readerSnapshot(tab.id),
                    mode: SnapshotMode.permissive,
                    autoresize: true,
                    child: reader,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Handles keyboard shortcuts that apply anywhere in the workspace.
class WorkspaceShortcuts extends StatelessWidget {
  const WorkspaceShortcuts({super.key, required this.app, required this.child});

  final AppController app;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final apple = AppShortcuts.isApple(context);
    return CallbackShortcuts(
      bindings: {
        ...AppShortcuts.primary(LogicalKeyboardKey.keyO, () => app.pickAndOpenPdf(), apple: apple),
        ...AppShortcuts.primary(LogicalKeyboardKey.comma, () => app.showPage(ShellPage.settings), apple: apple),
        ...AppShortcuts.primary(LogicalKeyboardKey.digit1, () => app.showPage(ShellPage.library), apple: apple),
        ...AppShortcuts.primary(LogicalKeyboardKey.digit2, () => app.showPage(ShellPage.annotations), apple: apple),
        ...AppShortcuts.primary(LogicalKeyboardKey.digit3, () => app.showPage(ShellPage.settings), apple: apple),
      },
      child: child,
    );
  }
}
