import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../design/tokens.dart';
import 'annotation_editors.dart';

/// Stops visited through explicit jumps. Continuous reading never fills the trail.
class PageHistory {
  final _back = <int>[], _forward = <int>[];
  bool get canBack => _back.isNotEmpty;
  bool get canForward => _forward.isNotEmpty;

  void record(int from, int to) {
    if (from == to) return;
    if (_back.isEmpty || _back.last != from) _back.add(from);
    if (_back.length > 64) _back.removeAt(0);
    _forward.clear();
  }

  int? back(int current) => _move(current, _back, _forward);
  int? forward(int current) => _move(current, _forward, _back);
  int? _move(int current, List<int> source, List<int> destination) {
    while (source.isNotEmpty && source.last == current) {
      source.removeLast();
    }
    if (source.isEmpty) return null;
    if (destination.isEmpty || destination.last != current) destination.add(current);
    return source.removeLast();
  }
}

/// The same page actions are available in a phone sheet, a desktop sidebar,
/// and a foldable's companion pane.
class PageNavigatorBar extends StatelessWidget {
  const PageNavigatorBar({super.key, required this.page, required this.count, required this.onPage});
  final int page, count;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    final size = context.isDesktop ? 36.0 : 44.0;
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: count <= 0
                  ? null
                  : () async {
                      final target = await showJumpToPage(context, current: page, count: count);
                      if (context.mounted && target != null) onPage(target);
                    },
              child: Text(count > 0 ? '第 $page / $count 页' : '页码', maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
        ),
        GlassButtonGroup(
          size: size,
          items: [
            GlassGroupItem(
              icon: Icons.chevron_left_rounded,
              tooltip: '上一页',
              onPressed: page > 1 ? () => onPage(page - 1) : null,
            ),
            GlassGroupItem(
              icon: Icons.chevron_right_rounded,
              tooltip: '下一页',
              onPressed: page < count ? () => onPage(page + 1) : null,
            ),
          ],
        ),
      ],
    );
  }
}
