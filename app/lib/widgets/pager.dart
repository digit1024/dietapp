import 'package:flutter/material.dart';

import '../core/config/test_keys.dart';
import '../theme.dart';

/// Shared Previous/Next control for offset-paginated lists (recipes, admin
/// users, the shared library, the audit log). The keys are overridable so each
/// screen keeps its own stable test handle.
class Pager extends StatelessWidget {
  const Pager({
    super.key,
    required this.page,
    required this.total,
    required this.limit,
    required this.onPageChanged,
    this.prevKey = TestKeys.adminPagePrev,
    this.nextKey = TestKeys.adminPageNext,
  });

  final int page;
  final int total;
  final int limit;
  final ValueChanged<int> onPageChanged;
  final Key prevKey;
  final Key nextKey;

  bool get _hasNext => page * limit < total;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          Text(
            'Page $page · $total total',
            style: AppText.ui(size: 12, color: scheme.onSurfaceVariant),
          ),
          const Spacer(),
          IconButton(
            key: prevKey,
            tooltip: 'Previous page',
            icon: const Icon(Icons.chevron_left),
            onPressed: page > 1 ? () => onPageChanged(page - 1) : null,
          ),
          IconButton(
            key: nextKey,
            tooltip: 'Next page',
            icon: const Icon(Icons.chevron_right),
            onPressed: _hasNext ? () => onPageChanged(page + 1) : null,
          ),
        ],
      ),
    );
  }
}
