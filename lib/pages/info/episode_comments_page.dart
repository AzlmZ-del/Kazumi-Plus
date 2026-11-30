import 'package:flutter/material.dart';
import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/card/user_comments_card.dart';
import 'package:kazumi/bean/widget/comments_control_bar.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/modules/bangumi/episode_item.dart';
import 'package:kazumi/modules/comments/comment_item.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';

/// Arguments passed through the route when opening [EpisodeCommentsPage].
class EpisodeCommentsArgs {
  const EpisodeCommentsArgs({
    required this.subjectTitle,
    required this.episode,
  });

  /// The subject title, so the header says which work these discussions belong to.
  final String subjectTitle;

  final EpisodeInfo episode;
}

/// Standalone discussion page for a single episode.
///
/// The list is not expanded inline inside the episode row: one episode can have
/// dozens of replies, which would stretch the episode list and make it harder to
/// get back to a specific episode.
class EpisodeCommentsPage extends StatefulWidget {
  const EpisodeCommentsPage({
    super.key,
    required this.subjectTitle,
    required this.episode,
    this.commentsLoader,
  });

  final String subjectTitle;
  final EpisodeInfo episode;

  /// Test seam: replaces the real request so tests avoid the network.
  final Future<List<EpisodeCommentItem>> Function()? commentsLoader;

  @override
  State<EpisodeCommentsPage> createState() => _EpisodeCommentsPageState();
}

class _EpisodeCommentsPageState extends State<EpisodeCommentsPage> {
  static const double _maxWidth = 950;

  List<EpisodeCommentItem> _comments = const [];
  bool _isLoading = true;
  bool _hasFailed = false;

  /// Newest first, matching the player's discussion panel.
  bool _isAscending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadComments();
    });
  }

  Future<void> _loadComments() async {
    setState(() {
      _isLoading = true;
      _hasFailed = false;
    });
    try {
      final loader = widget.commentsLoader;
      final comments = loader != null
          ? await loader()
          : (await BangumiApi.getBangumiCommentsByEpisodeID(widget.episode.id))
              .commentList;
      if (!mounted) return;
      setState(() {
        _comments = _sorted(comments);
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _hasFailed = true;
      });
    }
  }

  List<EpisodeCommentItem> _sorted(List<EpisodeCommentItem> comments) {
    final sorted = [...comments];
    sorted.sort(
      (a, b) => _isAscending
          ? a.comment.createdAt.compareTo(b.comment.createdAt)
          : b.comment.createdAt.compareTo(a.comment.createdAt),
    );
    return sorted;
  }

  void _toggleSortOrder() {
    setState(() {
      _isAscending = !_isAscending;
      _comments = _sorted(_comments);
    });
  }

  @override
  Widget build(BuildContext context) {
    final episode = widget.episode;
    return Scaffold(
      appBar: SysAppBar(
        title: Text(
          '${episode.episodeLabel()} 讨论',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final gutter = ((constraints.maxWidth - _maxWidth) / 2)
                .clamp(16.0, double.infinity)
                .toDouble();
            return CustomScrollView(
              scrollBehavior: const ScrollBehavior().copyWith(scrollbars: false),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 4),
                  sliver: SliverToBoxAdapter(child: _header(context)),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 4),
                  sliver: SliverToBoxAdapter(
                    child: CommentsControlBar(
                      availableWidth: constraints.maxWidth - gutter * 2,
                      count: _comments.length,
                      showCount:
                          (!_isLoading && !_hasFailed) || _comments.isNotEmpty,
                      isLoading: _isLoading,
                      isAscending: _isAscending,
                      canSort: _comments.length > 1,
                      onToggleSort: _toggleSortOrder,
                      onRefresh: _loadComments,
                    ),
                  ),
                ),
                ..._contentSlivers(gutter),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final episode = widget.episode;
    final meta = episode.metaLine();

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.subjectTitle.trim().isNotEmpty)
            Text(
              widget.subjectTitle.trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: 2),
          Text(
            episode.displayTitle(),
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              meta,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _contentSlivers(double gutter) {
    if (_isLoading && _comments.isEmpty) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 24),
          sliver: SliverList.builder(
            itemCount: 4,
            itemBuilder: (context, _) => const UserCommentsCardBone(),
          ),
        ),
      ];
    }

    if (_hasFailed && _comments.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: GeneralErrorWidget(
            title: '讨论加载失败',
            errMsg: '请检查网络连接后重试。',
            icon: Icons.cloud_off_rounded,
            onRetry: _loadComments,
          ),
        ),
      ];
    }

    if (_comments.isEmpty) {
      return [
        const SliverFillRemaining(
          hasScrollBody: false,
          child: GeneralEmptyState(
            icon: Icons.chat_bubble_outline_rounded,
            title: '本集还没有讨论',
          ),
        ),
      ];
    }

    final theme = Theme.of(context);
    return [
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: gutter),
        sliver: SliverList(
          key: ValueKey(_isAscending),
          delegate: SliverChildBuilderDelegate(
            (context, index) => UserCommentsCard.episode(
              _comments[index],
              key: ObjectKey(_comments[index]),
            ),
            childCount: _comments.length,
            addAutomaticKeepAlives: false,
          ),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            gutter,
            8,
            gutter,
            24 + MediaQuery.paddingOf(context).bottom,
          ),
          child: Text(
            '共 ${_comments.length} 条讨论 · 来自 Bangumi',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    ];
  }
}
