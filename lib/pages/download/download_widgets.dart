import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/card/rule_card.dart';
import 'package:kazumi/bean/widget/kazumi_menu.dart';
import 'package:kazumi/bean/widget/tonal_card.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/utils/format.dart';

const Duration _kExpandDuration = Duration(milliseconds: 250);
const Curve _kExpandCurve = Curves.easeInOutCubic;
const int _kStatusCollapsedLines = 2;

class DownloadRecordCard extends StatelessWidget {
  const DownloadRecordCard({
    super.key,
    required this.record,
    required this.expanded,
    required this.onToggle,
    required this.onResumeAll,
    required this.onDeleteAll,
    required this.onAddEpisodes,
    this.onOpenDetails,
    this.onOpenPlugin,
    required this.totalSpeed,
    required this.episodeTileBuilder,
  });

  final DownloadRecord record;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback onResumeAll;
  final VoidCallback onDeleteAll;
  final VoidCallback onAddEpisodes;

  /// Opens the bangumi detail page; null keeps the cover inert.
  final VoidCallback? onOpenDetails;

  /// Opens the source rule editor; null keeps the source tag inert.
  final VoidCallback? onOpenPlugin;

  final double totalSpeed;

  final List<Widget> Function() episodeTileBuilder;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final episodes = record.episodes.values;
    final totalCount = episodes.length;
    final completedCount = episodes
        .where((e) => e.status == DownloadStatus.completed)
        .length;
    final activeCount = episodes
        .where(
          (e) =>
              e.status == DownloadStatus.downloading ||
              e.status == DownloadStatus.converting ||
              e.status == DownloadStatus.resolving ||
              e.status == DownloadStatus.pending,
        )
        .length;
    final aggregateProgress = totalCount == 0
        ? 0.0
        : episodes.fold<double>(
                0,
                (sum, e) =>
                    sum +
                    (e.status == DownloadStatus.completed
                        ? 1.0
                        : e.progressPercent),
              ) /
              totalCount;
    final allCompleted = completedCount >= totalCount;

    final summaryBaseStyle = textTheme.bodySmall?.copyWith(
      color: colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final summaryItems = <Widget>[
      Text('$completedCount/$totalCount 已完成'),
      if (activeCount > 0) Text('$activeCount 项进行中'),
      if (activeCount > 0 && totalSpeed > 0)
        Text(
          formatSpeed(totalSpeed),
          style: summaryBaseStyle?.copyWith(
            color: colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TonalCard(
        elevation: 1.5,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _DownloadCover(
                      src: record.bangumiCover,
                      name: record.bangumiName,
                      onTap: onOpenDetails,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            record.bangumiName,
                            style: textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              height: 1.35,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (onOpenPlugin != null)
                                InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: onOpenPlugin,
                                  child: Tooltip(
                                    message: '编辑「${record.pluginName}」规则',
                                    child: RuleTag(
                                      label: record.pluginName,
                                      background:
                                          colorScheme.secondaryContainer,
                                      foreground:
                                          colorScheme.onSecondaryContainer,
                                    ),
                                  ),
                                )
                              else
                                RuleTag(
                                  label: record.pluginName,
                                  background: colorScheme.secondaryContainer,
                                  foreground: colorScheme.onSecondaryContainer,
                                ),
                              for (
                                var i = 0;
                                i < summaryItems.length;
                                i++
                              ) ...[
                                if (i > 0)
                                  Text(
                                    '·',
                                    style: summaryBaseStyle?.copyWith(
                                      color: colorScheme.outline,
                                    ),
                                  ),
                                DefaultTextStyle.merge(
                                  style: summaryBaseStyle,
                                  child: summaryItems[i],
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    KazumiMenuButton(
                      animated: false,
                      builder: (context, toggle) => IconButton(
                        icon: Icon(
                          Icons.more_vert_rounded,
                          size: 20,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        padding: EdgeInsets.zero,
                        tooltip: '更多操作',
                        onPressed: toggle,
                      ),
                      menuChildren: [
                        KazumiMenuItem(
                          label: '添加集数',
                          leadingIcon: const Icon(
                            Icons.playlist_add_rounded,
                            size: 18,
                          ),
                          onPressed: onAddEpisodes,
                        ),
                        KazumiMenuItem(
                          label: '全部开始',
                          leadingIcon: const Icon(
                            Icons.play_arrow_rounded,
                            size: 18,
                          ),
                          onPressed: onResumeAll,
                        ),
                        KazumiMenuItem(
                          label: '全部删除',
                          leadingIcon: const Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                          ),
                          destructive: true,
                          onPressed: onDeleteAll,
                        ),
                      ],
                    ),
                    SizedBox(
                      width: 36,
                      height: 36,
                      child: Center(
                        child: AnimatedRotation(
                          turns: expanded ? 0.5 : 0,
                          duration: _kExpandDuration,
                          curve: _kExpandCurve,
                          child: Icon(
                            Icons.expand_more_rounded,
                            size: 22,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (!allCompleted)
              Padding(
                padding: EdgeInsets.fromLTRB(12, 0, 12, expanded ? 8 : 12),
                child: LinearProgressIndicator(
                  value: aggregateProgress,
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(999),
                  stopIndicatorRadius: 0,
                  trackGap: 0,
                  backgroundColor: colorScheme.primary.withValues(alpha: 0.14),
                ),
              ),
            AnimatedSize(
              duration: _kExpandDuration,
              curve: _kExpandCurve,
              alignment: Alignment.topCenter,
              child: expanded
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                      child: Builder(
                        builder: (context) {
                          final tiles = episodeTileBuilder();
                          return Column(
                            children: [
                              for (
                                var index = 0;
                                index < tiles.length;
                                index++
                              ) ...[
                                if (index > 0)
                                  Divider(
                                    height: 1,
                                    indent: 62,
                                    endIndent: 12,
                                    color: colorScheme.outlineVariant
                                        .withValues(alpha: 0.38),
                                  ),
                                tiles[index],
                              ],
                            ],
                          );
                        },
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
          ],
        ),
      ),
    );
  }
}

class _DownloadCover extends StatelessWidget {
  const _DownloadCover({
    required this.src,
    required this.name,
    required this.onTap,
  });

  final String src;
  final String name;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(10);
    final cover = Container(
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(
          color: Theme.of(
            context,
          ).colorScheme.outlineVariant.withValues(alpha: 0.35),
          width: 0.8,
        ),
      ),
      child: NetworkImgLayer(
        src: src,
        width: 64,
        height: 88,
        borderRadius: radius,
      ),
    );
    if (onTap == null) return cover;
    return Tooltip(
      message: '查看「$name」详情',
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: cover,
      ),
    );
  }
}

class DownloadEpisodeTile extends StatelessWidget {
  const DownloadEpisodeTile({
    super.key,
    required this.episode,
    required this.statusText,
    this.detailText,
    this.actions = const [],
    this.onPlay,
  });

  final DownloadEpisode episode;
  final String statusText;

  /// Second status line; keeps a long progress line from pushing the row apart.
  final String? detailText;
  final List<Widget> actions;

  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final isError =
        episode.status == DownloadStatus.failed ||
        episode.errorMessage.isNotEmpty;
    final showProgress =
        episode.status == DownloadStatus.downloading ||
        episode.status == DownloadStatus.converting ||
        (episode.status == DownloadStatus.paused &&
            episode.progressPercent > 0);

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onPlay,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Status lines sit below the action buttons so they get the full
            // row width; beside the buttons they wrap on a narrow screen.
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: _EpisodeStatusBadge(episode: episode),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        episode.episodeName.isNotEmpty
                            ? episode.episodeName
                            : '第${episode.episodeNumber}集',
                        style: textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      _EpisodeStatusText(text: statusText, isError: isError),
                    ],
                  ),
                ),
                if (actions.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 2,
                    children: actions,
                  ),
                ],
              ],
            ),
            if (detailText != null)
              Padding(
                padding: const EdgeInsets.only(left: 54),
                child: Transform.translate(
                  offset: const Offset(0, -2),
                  child: Text(
                    detailText!,
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.4,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            if (showProgress)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  54,
                  detailText != null ? 5 : 8,
                  8,
                  2,
                ),
                child: LinearProgressIndicator(
                  value: episode.progressPercent,
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(999),
                  stopIndicatorRadius: 0,
                  trackGap: 0,
                  backgroundColor: colorScheme.primary.withValues(alpha: 0.14),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _EpisodeStatusText extends StatefulWidget {
  const _EpisodeStatusText({required this.text, required this.isError});

  final String text;
  final bool isError;

  @override
  State<_EpisodeStatusText> createState() => _EpisodeStatusTextState();
}

class _EpisodeStatusTextState extends State<_EpisodeStatusText> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: widget.isError ? colorScheme.error : colorScheme.onSurfaceVariant,
      height: 1.4,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: _kStatusCollapsedLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final overflows = painter.didExceedMaxLines;
        painter.dispose();

        final text = Text(
          widget.text,
          style: style,
          maxLines: _expanded ? null : _kStatusCollapsedLines,
          overflow: _expanded ? null : TextOverflow.ellipsis,
        );
        if (!overflows) return text;
        // A long message (a remux error dump) would otherwise stretch one
        // episode to a dozen lines; tapping the text reveals the rest.
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _expanded = !_expanded),
          child: text,
        );
      },
    );
  }
}

class _EpisodeStatusBadge extends StatelessWidget {
  const _EpisodeStatusBadge({required this.episode});

  final DownloadEpisode episode;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final label = episode.episodeNumber.toString().padLeft(2, '0');

    late final Color background;
    late final Color foreground;
    late final Color cornerColor;
    IconData? corner;
    _CornerMotion motion = _CornerMotion.none;

    switch (episode.status) {
      case DownloadStatus.completed:
        background = colorScheme.secondaryContainer.withValues(alpha: 0.72);
        foreground = colorScheme.onSecondaryContainer;
        cornerColor = colorScheme.onSecondaryContainer;
      case DownloadStatus.converting:
        background = colorScheme.primaryContainer;
        foreground = colorScheme.onPrimaryContainer;
        cornerColor = colorScheme.primary;
        corner = Icons.swap_horiz_rounded;
        motion = _CornerMotion.spin;
      case DownloadStatus.downloading:
        background = colorScheme.primaryContainer;
        foreground = colorScheme.onPrimaryContainer;
        cornerColor = colorScheme.primary;
        // The down arrow bobs along its own axis; the upload arrow points the
        // wrong way for a download.
        corner = Icons.arrow_downward_rounded;
        motion = _CornerMotion.bob;
      case DownloadStatus.resolving:
        background = colorScheme.primaryContainer;
        foreground = colorScheme.onPrimaryContainer;
        cornerColor = colorScheme.primary;
        corner = Icons.hourglass_empty_rounded;
        motion = _CornerMotion.spin;
      case DownloadStatus.failed:
        background = colorScheme.errorContainer;
        foreground = colorScheme.onErrorContainer;
        cornerColor = colorScheme.error;
        corner = Icons.error_outline_rounded;
      case DownloadStatus.paused:
        background = colorScheme.surfaceContainerHighest;
        foreground = colorScheme.onSurfaceVariant;
        cornerColor = colorScheme.onSurfaceVariant;
        corner = Icons.pause_rounded;
      case DownloadStatus.pending:
      default:
        background = colorScheme.surfaceContainerHighest;
        foreground = colorScheme.onSurfaceVariant;
        cornerColor = colorScheme.onSurfaceVariant;
        corner = Icons.schedule_rounded;
    }

    return Semantics(
      label: '第 ${episode.episodeNumber} 集',
      child: ExcludeSemantics(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              constraints: const BoxConstraints(minWidth: 42, minHeight: 40),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                label,
                style: textTheme.titleSmall?.copyWith(
                  color: foreground,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            if (corner != null)
              Positioned(
                right: -4,
                bottom: -4,
                child: Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: colorScheme.surface,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.45),
                      width: 1,
                    ),
                  ),
                  child: _AnimatedCornerIcon(
                    icon: corner,
                    color: cornerColor,
                    motion: motion,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

enum _CornerMotion { none, spin, bob }

/// Keeps the status icons that mean "in progress" moving; the resting states
/// stay still so a paused or failed episode does not look active.
class _AnimatedCornerIcon extends StatefulWidget {
  const _AnimatedCornerIcon({
    required this.icon,
    required this.color,
    required this.motion,
  });

  final IconData icon;
  final Color color;
  final _CornerMotion motion;

  @override
  State<_AnimatedCornerIcon> createState() => _AnimatedCornerIconState();
}

class _AnimatedCornerIconState extends State<_AnimatedCornerIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: _durationFor(widget.motion),
    );
    if (widget.motion != _CornerMotion.none) _controller.repeat();
  }

  static Duration _durationFor(_CornerMotion motion) =>
      motion == _CornerMotion.bob
      ? const Duration(milliseconds: 900)
      : const Duration(milliseconds: 1600);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.motion == _CornerMotion.none) return;
    final animate =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (animate && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!animate && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void didUpdateWidget(covariant _AnimatedCornerIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.motion == widget.motion) return;
    _controller.duration = _durationFor(widget.motion);
    if (widget.motion == _CornerMotion.none) {
      _controller.stop();
      _controller.value = 0;
    } else {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = Icon(widget.icon, size: 11, color: widget.color);
    if (widget.motion == _CornerMotion.none) return icon;
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        child: icon,
        builder: (context, child) {
          final value = _controller.value;
          if (widget.motion == _CornerMotion.spin) {
            return Transform.rotate(angle: value * 2 * math.pi, child: child);
          }
          final offset = math.sin(value * 2 * math.pi) * 1.5;
          return Transform.translate(offset: Offset(0, offset), child: child);
        },
      ),
    );
  }
}
