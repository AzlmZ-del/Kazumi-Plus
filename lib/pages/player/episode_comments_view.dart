import 'package:flutter/material.dart';

import 'package:kazumi/bean/card/user_comments_card.dart';
import 'package:kazumi/bean/widget/comments_control_bar.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/split_list_selector.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/modules/bangumi/episode_item.dart';
import 'package:kazumi/modules/comments/comment_item.dart';
import 'package:kazumi/pages/video/player_panel_layout.dart';

class EpisodeCommentsView extends StatelessWidget {
  const EpisodeCommentsView({
    super.key,
    required this.episode,
    required this.episodeInfo,
    required this.comments,
    required this.isLoading,
    required this.hasError,
    required this.isAscending,
    required this.onToggleSort,
    required this.onSelectEpisode,
    required this.onRefresh,
  });

  final int episode;
  final EpisodeInfo? episodeInfo;
  final List<EpisodeCommentItem> comments;
  final bool isLoading;
  final bool hasError;
  final bool isAscending;
  final VoidCallback onToggleSort;
  final VoidCallback onSelectEpisode;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return ColoredBox(
      color: colors.surface,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final gutter = playerPanelGutter(constraints.maxWidth);
          final contentWidth =
              (constraints.maxWidth - gutter * 2).clamp(0.0, double.infinity);
          final info = episodeInfo ?? EpisodeInfo.fromTemplate();
          final badgeText = info.badgeLabel(episode);
          final title = info.panelTitle(episode);

          return CustomScrollView(
            key: ValueKey('episode-comments-$episode'),
            scrollBehavior:
                playerPanelScrollBehavior(context, scrollbars: false),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 6),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SplitListSelectorCard(
                        leading: Text(badgeText),
                        title: title,
                        subtitle: info.displaySubtitle(episode),
                        semanticsLabel: '切换讨论分集，$badgeText，$title',
                        onTap: onSelectEpisode,
                      ),
                      const SizedBox(height: 8),
                      CommentsControlBar(
                        availableWidth: contentWidth,
                        count: comments.length,
                        showCount:
                            (!isLoading && !hasError) || comments.isNotEmpty,
                        isLoading: isLoading,
                        isAscending: isAscending,
                        canSort: comments.length > 1,
                        onToggleSort: onToggleSort,
                        onRefresh: onRefresh,
                      ),
                    ],
                  ),
                ),
              ),
              if (isLoading && comments.isEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(gutter, 6, gutter, 24),
                  sliver: SliverList.builder(
                    itemCount: 4,
                    itemBuilder: (_, _) => const UserCommentsCardBone(),
                  ),
                )
              else if (!isLoading && hasError && comments.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: GeneralErrorWidget(
                    compact: true,
                    icon: Icons.cloud_off_rounded,
                    title: '评论暂时未能加载',
                    errMsg: '请检查网络连接后重试',
                    onRetry: onRefresh,
                    retryText: '重试',
                  ),
                )
              else if (!isLoading && comments.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: GeneralEmptyState(
                    compact: true,
                    icon: Icons.forum_outlined,
                    title: '本集还没有讨论',
                    actions: [
                      StateActionButton.tonal(
                        onPressed: onSelectEpisode,
                        icon: Icons.swap_horiz_rounded,
                        text: '切换分集',
                      ),
                    ],
                  ),
                )
              else ...[
                if (hasError && !isLoading)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(gutter, 4, gutter, 10),
                    sliver: SliverToBoxAdapter(
                      child: _RefreshErrorBanner(onRetry: onRefresh),
                    ),
                  ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(gutter, 4, gutter, 0),
                  sliver: SliverList(
                    key: ValueKey(isAscending),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => KeepAlive(
                        // Retain BBCode image geometry and expanded discussions.
                        key: ObjectKey(comments[index]),
                        keepAlive: true,
                        child: IndexedSemantics(
                          index: index,
                          child: UserCommentsCard.episode(comments[index]),
                        ),
                      ),
                      childCount: comments.length,
                      addAutomaticKeepAlives: false,
                      addRepaintBoundaries: false,
                      addSemanticIndexes: false,
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      8,
                      16,
                      24 + MediaQuery.paddingOf(context).bottom,
                    ),
                    child: Text(
                      '共 ${comments.length} 条讨论 · 来自 Bangumi',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _RefreshErrorBanner extends StatelessWidget {
  const _RefreshErrorBanner({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
        child: Row(
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 18,
              color: colors.onErrorContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '刷新失败，已保留当前讨论',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onErrorContainer,
                      fontWeight: FontWeight.w500,
                    ),
              ),
            ),
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(
                foregroundColor: colors.onErrorContainer,
                minimumSize: const Size(48, 40),
              ),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}
