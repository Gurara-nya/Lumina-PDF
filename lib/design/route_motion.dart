import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

const _stillnessLimit = Duration(milliseconds: 500);

/// Waits until no transient frame animations are running (bounded by 500 ms so
/// an indefinite spinner never stalls deferred work). Avoids `Priority.idle`,
/// which spins the UI isolate on every event-loop turn while a ticker is live.
Future<void> whenNothingAnimates({int besides = 0}) async {
  final scheduler = SchedulerBinding.instance;
  final waited = Stopwatch()..start();
  while (scheduler.transientCallbackCount > besides && waited.elapsed < _stillnessLimit) {
    await scheduler.endOfFrame;
  }
}

/// Starts a scrollable's [cacheExtent] at 0 while its enclosing route or sheet
/// is arriving/animating, then widens it across idle frames so off-screen cards
/// and thumbnails never steal frame budget mid-transition.
class ArrivalCacheExtentBuilder extends StatefulWidget {
  const ArrivalCacheExtentBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, double? cacheExtent) builder;

  @override
  State<ArrivalCacheExtentBuilder> createState() => _ArrivalCacheExtentBuilderState();
}

class _ArrivalCacheExtentBuilderState extends State<ArrivalCacheExtentBuilder> {
  static const _steps = <double?>[0, 140, null];

  var _scheduled = false;
  var _step = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scheduled) return;
    _scheduled = true;
    unawaited(_widen());
  }

  Future<void> _widen() async {
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    if (animation != null && animation.isAnimating) {
      final settled = Completer<void>();
      late final AnimationStatusListener listener;
      listener = (status) {
        if (!animation.isAnimating && !settled.isCompleted) {
          animation.removeStatusListener(listener);
          settled.complete();
        }
      };
      animation.addStatusListener(listener);
      if (animation.isAnimating) {
        await settled.future.timeout(_stillnessLimit, onTimeout: () {
          animation.removeStatusListener(listener);
        });
      } else {
        animation.removeStatusListener(listener);
      }
    }
    if (!mounted) return;
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted) return;
    await whenNothingAnimates();
    for (var next = 1; next < _steps.length; next++) {
      if (!mounted) return;
      setState(() => _step = next);
      if (next + 1 < _steps.length) {
        await SchedulerBinding.instance.endOfFrame;
      }
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _steps[_step]);
}

/// Rebuilds its child inside a [LayoutBuilder] only when `maxWidth` changes,
/// so dragging a bottom sheet between heights does not rebuild every list row
/// on every drag frame.
class WidthBuilder extends StatefulWidget {
  const WidthBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, double width) builder;

  @override
  State<WidthBuilder> createState() => _WidthBuilderState();
}

class _WidthBuilderState extends State<WidthBuilder> {
  _WidthBuilt? _built;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (_, constraints) {
        final width = constraints.maxWidth;
        final built = _built;
        if (built != null && built.width == width && identical(built.builder, widget.builder)) {
          return built;
        }
        return _built = _WidthBuilt(width: width, builder: widget.builder);
      },
    );
  }
}

class _WidthBuilt extends StatelessWidget {
  const _WidthBuilt({required this.width, required this.builder});

  final double width;
  final Widget Function(BuildContext context, double width) builder;

  @override
  Widget build(BuildContext context) => builder(context, width);
}

/// Retains the subtree returned by [builder] while [inputs] remain equal.
class MemoBuilder extends StatefulWidget {
  const MemoBuilder({super.key, required this.inputs, required this.builder});

  final List<Object?> inputs;
  final WidgetBuilder builder;

  @override
  State<MemoBuilder> createState() => _MemoBuilderState();
}

class _MemoBuilderState extends State<MemoBuilder> {
  Widget? _built;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _built = null;
  }

  @override
  void didUpdateWidget(covariant MemoBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.inputs, widget.inputs)) {
      _built = null;
    }
  }

  @override
  void reassemble() {
    super.reassemble();
    _built = null;
  }

  @override
  Widget build(BuildContext context) => _built ??= widget.builder(context);
}
