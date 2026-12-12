import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_rating_bar/flutter_rating_bar.dart';
import 'package:kazumi/bean/dialog/image_save_sheet.dart';
import 'package:kazumi/bean/widget/collect_button.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/bean/widget/image_preview.dart';
import 'package:kazumi/pages/info/info_quick_actions.dart';
import 'package:kazumi/utils/device.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:skeletonizer/skeletonizer.dart';

// Video card with a horizontal layout.
class BangumiInfoCardV extends StatefulWidget {
  const BangumiInfoCardV({
    super.key,
    required this.bangumiItem,
    required this.isLoading,
    required this.showRating,
  });

  final BangumiItem bangumiItem;
  final bool isLoading;
  final bool showRating;

  @override
  State<BangumiInfoCardV> createState() => _BangumiInfoCardVState();
}

class _BangumiInfoCardVState extends State<BangumiInfoCardV> {
  int touchedIndex = -1;
  bool _savingCover = false;

  /// Tapping the rating row on narrow screens switches the card to the rating breakdown.
  bool _showVotes = false;

  @override
  void didUpdateWidget(covariant BangumiInfoCardV oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bangumiItem.id != widget.bangumiItem.id) {
      _showVotes = false;
    }
  }

  String get _airDateLabel {
    final raw = widget.bangumiItem.airDate;
    if (raw.isEmpty) return '2000-11-11';
    final date = DateTime.tryParse(raw);
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw) ||
        date == null ||
        date.toIso8601String().split('T').first != raw) {
      return raw;
    }
    return '$raw（周${'一二三四五六日'[date.weekday - 1]}）';
  }

  Future<void> _saveCover() async {
    if (_savingCover) return;
    setState(() => _savingCover = true);
    try {
      await InfoQuickActions.saveCover(context, widget.bangumiItem);
    } finally {
      if (mounted) setState(() => _savingCover = false);
    }
  }

  /// Preview the original cover at full resolution with the card's matching Hero tag.
  void _openCoverPreview() {
    final imageUrl = InfoQuickActions.coverImageUrl(widget.bangumiItem);
    if (imageUrl.isEmpty) return;
    ImageViewer.show(
      context,
      imageUrls: [imageUrl],
      heroTag: widget.bangumiItem.id,
      fileBaseName: InfoQuickActions.coverFileName(widget.bangumiItem),
    );
  }

  /// Long-press saves the original, JPG or PNG directly; tapping still opens the preview.
  Future<void> _showCoverSaveSheet() async {
    final imageUrl = InfoQuickActions.coverImageUrl(widget.bangumiItem);
    if (imageUrl.isEmpty) return;
    await showImageSaveSheet(
      context,
      imageUrl: imageUrl,
      fileBaseName: InfoQuickActions.coverFileName(widget.bangumiItem),
      label: '封面',
    );
  }

  Widget _quickActionButton({
    required IconData icon,
    required String tooltip,
    VoidCallback? onPressed,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 35, height: 35),
      style: IconButton.styleFrom(
        backgroundColor: scheme.primary,
        foregroundColor: Colors.white,
        disabledForegroundColor: Colors.white70,
        disabledBackgroundColor: scheme.primary,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        // Shrink tap targets to preserve the 35dp buttons, 8dp gaps and alignment with the collect button.
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }

  Widget get _quickActionsRow {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _quickActionButton(
          icon: Icons.download_rounded,
          tooltip: _savingCover ? '保存中…' : '保存封面',
          onPressed: _savingCover ? null : _saveCover,
        ),
        const SizedBox(width: 8),
        _quickActionButton(
          icon: Icons.travel_explore_rounded,
          tooltip: '内部浏览',
          onPressed: () =>
              InfoQuickActions.openInternally(context, widget.bangumiItem),
        ),
        const SizedBox(width: 8),
        _quickActionButton(
          icon: Icons.open_in_new_rounded,
          tooltip: '外部打开',
          onPressed: () =>
              InfoQuickActions.openExternally(context, widget.bangumiItem),
        ),
        const SizedBox(width: 8),
        _quickActionButton(
          icon: Icons.share_rounded,
          tooltip: '分享番剧',
          onPressed: () => InfoQuickActions.share(context, widget.bangumiItem),
        ),
      ],
    );
  }

  /// Both layouts share vote counts above bars and percentages above scores on the horizontal axis.
  Widget _buildBarChart() {
    final List<int> counts = widget.bangumiItem.votesCount;
    final int total = widget.bangumiItem.votes;
    final int maxCount = counts.isEmpty
        ? 0
        : counts.reduce((a, b) => a > b ? a : b);
    // Use the actual maximum count with 24% headroom to avoid clipping the tallest bar's label.
    final double chartMaxY = maxCount <= 0 ? 1.0 : maxCount * 1.24;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Scale ten equal slots, bars and labels to avoid overlap in narrow landscape sidebars.
        final double slot = constraints.maxWidth / 10;
        final double barWidth = (slot * 0.6).clamp(5.0, 20.0).toDouble();
        final double countFontSize = (slot * 0.42).clamp(6.5, 9.0).toDouble();
        final double percentFontSize = (slot * 0.34).clamp(5.5, 7.5).toDouble();
        final TextStyle axisStyle = TextStyle(
          fontSize: countFontSize,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        );
        return BarChart(
          duration: const Duration(milliseconds: 80),
          BarChartData(
            maxY: maxCount > 0 ? chartMaxY : 1,
            borderData: FlBorderData(show: false),
            gridData: FlGridData(show: false),
            barTouchData: BarTouchData(
              touchCallback: (FlTouchEvent event, barTouchResponse) {
                setState(() {
                  if (!event.isInterestedForInteractions ||
                      barTouchResponse == null ||
                      barTouchResponse.spot == null) {
                    touchedIndex = -1;
                    return;
                  }
                  touchedIndex = barTouchResponse.spot!.touchedBarGroupIndex;
                });
              },
              touchTooltipData: BarTouchTooltipData(
                getTooltipColor: (_) =>
                    Theme.of(context).colorScheme.inverseSurface,
                getTooltipItem: (group, groupIndex, rod, rodIndex) {
                  final int count = counts[groupIndex];
                  final double percentage = total == 0
                      ? 0
                      : count / total * 100;
                  return BarTooltipItem(
                    '${percentage.toStringAsFixed(1)}% ($count人)',
                    TextStyle(
                      color: Theme.of(context).colorScheme.onInverseSurface,
                    ),
                  );
                },
              ),
            ),
            barGroups: List<BarChartGroupData>.generate(
              10,
              (i) => BarChartGroupData(
                x: i + 1,
                barRods: [
                  BarChartRodData(
                    toY: counts[i].toDouble(),
                    color: touchedIndex == i
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).disabledColor,
                    width: barWidth,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(3),
                    ),
                    label: BarChartRodLabel(
                      show: counts[i] > 0,
                      text: '${counts[i]}',
                      offset: const Offset(0, 4),
                      style: axisStyle.copyWith(
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            titlesData: FlTitlesData(
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  // Scale the axis height with both percentage and score labels to avoid excess space.
                  reservedSize:
                      (countFontSize * 1.8 + percentFontSize * 1.5 + 8)
                          .clamp(30.0, 46.0)
                          .toDouble(),
                  getTitlesWidget: (value, meta) {
                    final int score = value.toInt();
                    final Widget scoreText = Text(
                      score.toString(),
                      style: axisStyle,
                    );
                    if (score < 1 || score > counts.length) {
                      return SideTitleWidget(
                        meta: meta,
                        space: 10,
                        child: scoreText,
                      );
                    }
                    final double percentage = total == 0
                        ? 0
                        : counts[score - 1] / total * 100;
                    return SideTitleWidget(
                      meta: meta,
                      space: 6,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${percentage.toStringAsFixed(1)}%',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.visible,
                            style: TextStyle(
                              fontSize: percentFontSize,
                              height: 1.1,
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 2),
                          scoreText,
                        ],
                      ),
                    );
                  },
                ),
              ),
              topTitles: const AxisTitles(),
              leftTitles: const AxisTitles(),
              rightTitles: const AxisTitles(),
            ),
          ),
        );
      },
    );
  }

  /// Use Flexible for the wide-screen rating sidebar; a fixed aspect ratio would overflow its width.
  Widget get voteBarChart {
    return Flexible(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('  评分透视:'),
          SizedBox(height: 16),
          Expanded(child: _buildBarChart()),
        ],
      ),
    );
  }

  /// Full-width rating panel for narrow screens with a top button returning to show details.
  Widget _votesPanel(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final String summary = widget.showRating
        ? '${widget.bangumiItem.votes} 人 · ${widget.bangumiItem.ratingScore} 分 · #${widget.bangumiItem.rank}'
        : '*** 人 · *** 分 · ***';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('评分透视', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            IconButton(
              tooltip: '收起点评分',
              onPressed: () => setState(() => _showVotes = false),
              icon: const Icon(Icons.swap_horiz_rounded, size: 20),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Expanded(child: _buildBarChart()),
      ],
    );
  }

  /// Keep the title outside the flipping area so it stays fixed when switching panels.
  Widget _titleLine(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: () =>
          InfoQuickActions.copyTitle(context, widget.bangumiItem),
      child: Text(
        widget.bangumiItem.nameCn == ''
            ? widget.bangumiItem.name
            : (widget.bangumiItem.nameCn),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.headlineSmall,
      ),
    );
  }

  Widget _infoPanel(BuildContext context, {required bool canToggleVotes}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Flexible(
                child: AspectRatio(
                  aspectRatio: 0.65,
                  child: LayoutBuilder(
                    builder: (context, boxConstraints) {
                      final double maxWidth = boxConstraints.maxWidth;
                      final double maxHeight = boxConstraints.maxHeight;
                      return GestureDetector(
                        // Tap to preview; long-press or desktop right-click opens the original/JPG/PNG save sheet.
                        onTap: _openCoverPreview,
                        onLongPress: _showCoverSaveSheet,
                        onSecondaryTap: isDesktop() ? _showCoverSaveSheet : null,
                        child: Hero(
                          transitionOnUserGestures: true,
                          flightShuttleBuilder:
                              NetworkImgLayer.heroFlightShuttleBuilder,
                          tag: widget.bangumiItem.id,
                          child: NetworkImgLayer(
                            src: widget.bangumiItem.images['large'] ?? '',
                            width: maxWidth,
                            height: maxHeight,
                            fadeInDuration: const Duration(milliseconds: 0),
                            fadeOutDuration: const Duration(milliseconds: 0),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              SizedBox(width: 16),
              Flexible(
                child: Skeletonizer(
                  enabled: widget.isLoading,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Shrink under large system font so the collect button stays inside the fixed-height card.
                      Flexible(
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.only(bottom: 8),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.topLeft,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('放送开始:'),
                                Text(
                                  _airDateLabel,
                                  style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.bold,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                                ),
                                SizedBox(height: 8),
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: canToggleVotes
                                      ? () => setState(() => _showVotes = true)
                                      : null,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            widget.showRating
                                                ? '${widget.bangumiItem.votes} 人评分:'
                                                : '*** 人评分:',
                                          ),
                                          if (canToggleVotes) ...[
                                            const SizedBox(width: 4),
                                            Icon(
                                              Icons.bar_chart_rounded,
                                              size: 14,
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.primary,
                                            ),
                                          ],
                                        ],
                                      ),
                                      if (widget.isLoading)
                                        // Skeleton loader placeholder.
                                        Text(
                                          '10.0 ********',
                                          style: TextStyle(
                                            fontSize: 20,
                                            fontWeight: FontWeight.bold,
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.primary,
                                          ),
                                        ),
                                      if (!widget.isLoading)
                                        Row(
                                          children: [
                                            Text(
                                              widget.showRating
                                                  ? '${widget.bangumiItem.ratingScore}'
                                                  : '***',
                                              style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.bold,
                                                color: Theme.of(
                                                  context,
                                                ).colorScheme.primary,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            RatingBarIndicator(
                                              itemCount: 5,
                                              rating: widget.showRating
                                                  ? widget
                                                            .bangumiItem
                                                            .ratingScore
                                                            .toDouble() /
                                                        2
                                                  : 0,
                                              itemBuilder: (context, index) =>
                                                  Icon(
                                                    Icons.star_rounded,
                                                    color: Theme.of(
                                                      context,
                                                    ).colorScheme.primary,
                                                  ),
                                              itemSize: 20.0,
                                            ),
                                          ],
                                        ),
                                    ],
                                  ),
                                ),
                                SizedBox(height: 8),
                                Text('Bangumi Ranked:'),
                                Text(
                                  widget.showRating
                                      ? '#${widget.bangumiItem.rank}'
                                      : '***',
                                  style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.bold,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      // Shift painting up by 5dp without changing spaceBetween gaps or the collect button's position.
                      Transform.translate(
                        offset: const Offset(0, -5),
                        child: _quickActionsRow,
                      ),
                      SizedBox(
                        width: 120,
                        height: 40,
                        child: CollectButton.extend(
                          bangumiItem: widget.bangumiItem,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.showRating &&
                  MediaQuery.sizeOf(context).width >=
                      LayoutBreakpoint.compact['width']! &&
                  !widget.isLoading)
                voteBarChart,
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // Wide screens already show the rating sidebar, so panel switching is unnecessary.
    final bool canToggleVotes =
        !widget.isLoading &&
        widget.showRating &&
        MediaQuery.sizeOf(context).width < LayoutBreakpoint.compact['width']!;
    final bool showingVotes = _showVotes && canToggleVotes;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Shrink below 300dp, but retain 300dp below 200dp during collapse to let the AppBar clip without jitter.
        final double available = constraints.maxHeight;
        final double cardHeight = available.isFinite && available >= 200.0
            ? math.min(300.0, available)
            : 300.0;
        return Container(
          height: cardHeight,
          constraints: const BoxConstraints(maxWidth: 950),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Keep the title fixed outside the flipping area.
              _titleLine(context),
              const SizedBox(height: 16),
              Expanded(
                child: TweenAnimationBuilder<double>(
                  // 0 shows details and 1 shows ratings; target changes continue from the current progress.
                  tween: Tween<double>(begin: 0, end: showingVotes ? 1 : 0),
                  duration: const Duration(milliseconds: 450),
                  curve: Curves.easeInOutCubic,
                  builder: (context, value, child) {
                    // Switch faces at 90 degrees and keep each within ±90 degrees so text is never mirrored.
                    final bool showVotesFace = value >= 0.5;
                    final double angle = showVotesFace
                        ? math.pi * (1 - value)
                        : -math.pi * value;
                    return ClipRect(
                      child: Transform(
                        alignment: Alignment.center,
                        transform: Matrix4.identity()
                          ..setEntry(3, 2, 0.001)
                          ..rotateY(angle),
                        child: showVotesFace
                            ? _votesPanel(context)
                            : _infoPanel(
                                context,
                                canToggleVotes: canToggleVotes,
                              ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
