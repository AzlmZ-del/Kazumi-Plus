import 'package:flutter/material.dart';

import 'package:kazumi/bean/widget/connected_button_group.dart';
import 'package:kazumi/bean/widget/refresh_icon_button.dart';

/// Header above a Bangumi discussion list: count badge, sort order and refresh.
///
/// Shared by the player panel and the standalone episode discussion page so
/// both read as the same list.
class CommentsControlBar extends StatelessWidget {
  const CommentsControlBar({
    super.key,
    required this.availableWidth,
    required this.count,
    required this.showCount,
    required this.isLoading,
    required this.isAscending,
    required this.canSort,
    required this.onToggleSort,
    required this.onRefresh,
  });

  final double availableWidth;
  final int count;
  final bool showCount;
  final bool isLoading;
  final bool isAscending;
  final bool canSort;
  final VoidCallback onToggleSort;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final compactSort = availableWidth < 324 || textScale > 1.25;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    '讨论',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colors.onSurface,
                    ),
                  ),
                ),
                if (showCount) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '$count',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (!compactSort)
            ConnectedButtonGroup<bool>(
              expanded: false,
              segments: const [
                ButtonSegment<bool>(
                  value: false,
                  label: Text('最新'),
                ),
                ButtonSegment<bool>(
                  value: true,
                  label: Text('最早'),
                ),
              ],
              selected: isAscending,
              onSelected: canSort
                  ? (ascending) {
                      if (ascending != isAscending) onToggleSort();
                    }
                  : null,
            )
          else
            IconButton.filledTonal(
              tooltip: isAscending ? '最早优先，切换为最新优先' : '最新优先，切换为最早优先',
              onPressed: canSort ? onToggleSort : null,
              style: IconButton.styleFrom(
                minimumSize: const Size(40, 40),
                backgroundColor: colors.surfaceContainer,
                foregroundColor: colors.onSurfaceVariant,
              ),
              icon: Icon(
                isAscending
                    ? Icons.arrow_upward_rounded
                    : Icons.arrow_downward_rounded,
                size: 20,
              ),
            ),
          const SizedBox(width: 6),
          RefreshIconButton(
            loading: isLoading,
            onPressed: onRefresh,
            tooltip: '刷新评论',
            loadingLabel: '正在加载评论',
          ),
        ],
      ),
    );
  }
}
