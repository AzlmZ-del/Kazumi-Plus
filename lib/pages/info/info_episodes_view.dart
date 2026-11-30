import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/modules/bangumi/episode_item.dart';
import 'package:kazumi/pages/info/episode_comments_page.dart';
import 'package:skeletonizer/skeletonizer.dart';

/// The "episodes" tab of the detail page.
///
/// Groups episodes by type and expands a single episode's summary in place, so
/// tapping a row cannot start playback by accident.
class InfoEpisodesView extends StatelessWidget {
  const InfoEpisodesView({
    super.key,
    required this.subjectTitle,
    required this.episodes,
    required this.isLoading,
    required this.hasLoaded,
    required this.hasError,
    required this.requiresLogin,
    required this.onRetry,
  });

  static const double _maxWidth = 950;

  /// Group order is fixed; unknown types all land in "other".
  static const List<String> _groupOrder = ['正片', '特别篇', '主题曲', '其他'];

  final List<EpisodeInfo> episodes;
  final bool isLoading;
  final bool hasLoaded;
  final bool hasError;

  /// The subject title, passed to the episode discussion page as context.
  final String subjectTitle;

  /// On the direct route an anonymous caller gets no episodes for R18 entries.
  final bool requiresLogin;

  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (BuildContext context) {
        return CustomScrollView(
          scrollBehavior: const ScrollBehavior().copyWith(scrollbars: false),
          key: const PageStorageKey<String>('剧集'),
          slivers: <Widget>[
            SliverOverlapInjector(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
            ),
            SliverLayoutBuilder(
              builder: (context, constraints) {
                if (hasError) {
                  return SliverFillRemaining(
                    hasScrollBody: false,
                    child: GeneralErrorWidget(
                      title: '剧集列表加载失败',
                      errMsg: requiresLogin
                          ? '该条目需要登录 Bangumi 后才能查看剧集。'
                          : '请检查网络连接后重试。',
                      onRetry: onRetry,
                      actions: requiresLogin
                          ? [
                              TextButton(
                                onPressed: () =>
                                    context.pushNamed('/settings/sync'),
                                child: const Text('去登录'),
                              ),
                            ]
                          : const [],
                    ),
                  );
                }

                if (hasLoaded && episodes.isEmpty) {
                  return SliverFillRemaining(
                    hasScrollBody: false,
                    child: GeneralEmptyState(
                      icon: Icons.format_list_numbered_rounded,
                      title: requiresLogin ? '登录后可查看剧集' : '暂无剧集信息',
                      actions: requiresLogin
                          ? [
                              FilledButton.tonal(
                                onPressed: () =>
                                    context.pushNamed('/settings/sync'),
                                child: const Text('去登录'),
                              ),
                            ]
                          : const [],
                    ),
                  );
                }

                final horizontalPadding =
                    ((constraints.crossAxisExtent - _maxWidth) / 2)
                        .clamp(16.0, double.infinity)
                        .toDouble();

                if (!hasLoaded || isLoading) {
                  return SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPadding,
                      16,
                      horizontalPadding,
                      24,
                    ),
                    sliver: SliverList.builder(
                      itemCount: 5,
                      itemBuilder: (context, _) => const _EpisodeSkeletonRow(),
                    ),
                  );
                }

                final groups = _groupEpisodes(episodes);
                final children = <Widget>[];
                // Only the nearest upcoming episode shows a countdown; per-row
                // labels would outshout the titles.
                final now = DateTime.now();
                final nearestUpcoming = _nearestUpcoming(episodes, now);
                for (final entry in groups.entries) {
                  children.add(
                    _GroupHeader(title: entry.key, count: entry.value.length),
                  );
                  for (final episode in entry.value) {
                    children.add(
                      _EpisodeRow(
                        episode: episode,
                        subjectTitle: subjectTitle,
                        now: now,
                        countdownDays: identical(episode, nearestUpcoming)
                            ? episode.daysUntilAir(now)
                            : null,
                      ),
                    );
                  }
                }

                return SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPadding,
                    8,
                    horizontalPadding,
                    24,
                  ),
                  sliver: SliverList.list(children: children),
                );
              },
            ),
          ],
        );
      },
    );
  }

  /// Finds the nearest not-yet-aired episode; null when nothing is upcoming.
  EpisodeInfo? _nearestUpcoming(List<EpisodeInfo> items, DateTime now) {
    EpisodeInfo? nearest;
    DateTime? nearestDate;
    for (final episode in items) {
      if (!episode.isUpcoming(now)) continue;
      final date = episode.parsedAirDate();
      if (date == null) continue;
      if (nearestDate == null || date.isBefore(nearestDate)) {
        nearest = episode;
        nearestDate = date;
      }
    }
    return nearest;
  }

  Map<String, List<EpisodeInfo>> _groupEpisodes(List<EpisodeInfo> items) {
    final grouped = <String, List<EpisodeInfo>>{};
    for (final episode in items) {
      grouped.putIfAbsent(episode.readTypeLabel(), () => []).add(episode);
    }
    for (final list in grouped.values) {
      list.sort((a, b) => a.episode.compareTo(b.episode));
    }
    // Keep the fixed order so response ordering cannot move a group.
    final ordered = <String, List<EpisodeInfo>>{};
    for (final name in _groupOrder) {
      final list = grouped.remove(name);
      if (list != null && list.isNotEmpty) {
        ordered[name] = list;
      }
    }
    ordered.addAll(grouped);
    return ordered;
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.title, required this.count});

  final String title;
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Row(
        children: [
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: theme.colorScheme.onSurface,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$count 集',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _EpisodeRow extends StatefulWidget {
  const _EpisodeRow({
    required this.episode,
    required this.subjectTitle,
    required this.now,
    this.countdownDays,
  });

  final EpisodeInfo episode;

  /// Carries the subject title into the episode discussion page.
  final String subjectTitle;

  /// The clock used to decide "not aired yet", passed in once per list build so
  /// rows do not each read it.
  final DateTime now;

  /// Set only on the nearest upcoming episode, to render "in N days".
  final int? countdownDays;

  @override
  State<_EpisodeRow> createState() => _EpisodeRowState();
}

class _EpisodeRowState extends State<_EpisodeRow>
    with SingleTickerProviderStateMixin {
  /// Matches `ExpansionTile`: 200ms with `Curves.easeIn` by default.
  static const Duration _expandDuration = Duration(milliseconds: 200);

  late final AnimationController _expandController;
  late final CurvedAnimation _heightFactor;

  bool _expanded = false;

  String get _metaLine => widget.episode.metaLine();

  @override
  void initState() {
    super.initState();
    _expandController = AnimationController(
      duration: _expandDuration,
      vsync: this,
    );
    _heightFactor = CurvedAnimation(
      parent: _expandController,
      curve: Curves.easeIn,
    );
  }

  @override
  void dispose() {
    _heightFactor.dispose();
    _expandController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _EpisodeRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A recycled row must not carry the previous episode's expansion over.
    if (oldWidget.episode.id != widget.episode.id ||
        oldWidget.episode.episode != widget.episode.episode) {
      _expanded = false;
      _expandController.value = 0;
    }
  }

  void _toggleExpanded() {
    setState(() {
      _expanded = !_expanded;
      if (_expanded) {
        _expandController.forward();
      } else {
        _expandController.reverse();
      }
    });
  }

  /// Discussions get their own page: dozens of replies inline would stretch the
  /// episode list.
  void _openComments() {
    context.pushNamed(
      '/info/episode/comments',
      arguments: EpisodeCommentsArgs(
        subjectTitle: widget.subjectTitle,
        episode: widget.episode,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final episode = widget.episode;
    final hasDesc = episode.desc.trim().isNotEmpty;
    final upcoming = episode.isUpcoming(widget.now);
    final faded = colors.onSurfaceVariant.withValues(alpha: 0.6);
    final titleColor = upcoming ? faded : colors.onSurface;
    final metaColor = upcoming
        ? colors.onSurfaceVariant.withValues(alpha: 0.5)
        : colors.onSurfaceVariant;

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: colors.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: InkWell(
        onTap: hasDesc ? _toggleExpanded : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 42,
                    child: Text(
                      episode.episodeLabel(),
                      style: theme.textTheme.titleMedium?.copyWith(
                        // An unaired episode fades its number along with the row.
                        color: upcoming ? faded : colors.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                episode.displayTitle(),
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  color: titleColor,
                                ),
                              ),
                            ),
                            if (widget.countdownDays != null) ...[
                              const SizedBox(width: 8),
                              _CountdownBadge(days: widget.countdownDays!),
                            ],
                          ],
                        ),
                        if (_metaLine.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            _metaLine,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: metaColor,
                            ),
                          ),
                        ],
                        const SizedBox(height: 4),
                        _CommentToggle(
                          count: episode.commentCount,
                          color: upcoming ? faded : colors.primary,
                          onTap: _openComments,
                        ),
                      ],
                    ),
                  ),
                  if (hasDesc)
                    AnimatedRotation(
                      turns: _expanded ? 0.25 : 0,
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : _expandDuration,
                      child: Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: metaColor,
                      ),
                    ),
                ],
              ),
              if (hasDesc)
                ClipRect(
                  child: AnimatedBuilder(
                    animation: _heightFactor,
                    builder: (context, child) => Align(
                      alignment: Alignment.topCenter,
                      heightFactor: _heightFactor.value,
                      child: child,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 10),
                        Text(
                          episode.desc,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// In-row discussion entry; tapping it opens that episode's discussion page.
///
/// [count] is 0 when the transport omits the count (the mirror does), in which
/// case the label drops the number instead of hiding the entry.
class _CommentToggle extends StatelessWidget {
  const _CommentToggle({
    required this.count,
    required this.color,
    required this.onTap,
  });

  final int count;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = count > 0 ? '$count 条讨论' : '讨论';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Nudge both icons down 1.5px so they sit visually centered against
              // the "N discussions" label.
              Transform.translate(
                offset: const Offset(0, 1.5),
                child: Icon(
                  Icons.chat_bubble_outline_rounded,
                  size: 13,
                  color: color,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(color: color),
              ),
              const SizedBox(width: 2),
              Transform.translate(
                offset: const Offset(0, 1.5),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 14,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CountdownBadge extends StatelessWidget {
  const _CountdownBadge({required this.days});

  final int days;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '还有 $days 天',
        style: theme.textTheme.labelSmall?.copyWith(
          color: colors.onSecondaryContainer,
        ),
      ),
    );
  }
}

class _EpisodeSkeletonRow extends StatelessWidget {
  const _EpisodeSkeletonRow();

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        child: Skeletonizer.zone(
          child: Row(
            children: [
              Bone.text(fontSize: 16, width: 26),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Bone.text(width: 180),
                    const SizedBox(height: 6),
                    Bone.text(fontSize: 11, width: 120),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
