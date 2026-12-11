import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kazumi/bean/card/network_img_layer.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/site_schedule.dart';

/// A moment group on the timeline.
///
/// Entries on the same day that air at the same time are merged into one group,
/// matching the "same moment · N titles" badge of the reference design.
class AgendaGroup {
  const AgendaGroup({this.time, required this.entries});

  /// The group's airing time; null when no entry in the group has one.
  final DateTime? time;

  final List<AgendaEntry> entries;

  bool get isShared => entries.length > 1;

  bool hasReached(DateTime now) => time != null && !time!.isAfter(now);

  String get timeLabel {
    final value = time;
    if (value == null) return '';
    final hour = value.hour.toString().padLeft(2, '0');
    final minute = value.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }
}

/// A single bangumi entry on the timeline.
class AgendaEntry {
  const AgendaEntry({required this.item, this.schedule, this.episodeLabel});

  final BangumiItem item;

  /// Platform schedule for the day; null when bangumi-data is unavailable.
  final SiteSchedule? schedule;

  /// Resolved episode label, e.g. "episode 7 · title".
  final String? episodeLabel;

  String get episodeLine {
    final label = episodeLabel;
    if (label != null && label.isNotEmpty) return label;
    return '本集信息待公布';
  }

  String get platformLine {
    final current = schedule;
    final primary = current?.primary;
    if (primary == null) return '平台时间未确认';
    final count = current!.platforms.length;
    return count > 1 ? '${primary.label} · $count个平台' : primary.label;
  }

  DateTime? get time => schedule?.airTime;
}

/// Buckets a day's entries by airing time.
///
/// The original order of [items] (the page sort button's result) is kept only
/// within the same moment: once the timeline is ordered by time, sorting across
/// moments is meaningless.
List<AgendaGroup> groupAgenda(List<AgendaEntry> entries) {
  final indexed = <(int, AgendaEntry)>[];
  for (var i = 0; i < entries.length; i++) {
    indexed.add((i, entries[i]));
  }
  // List.sort is not stable; fall back to the original index so the page sort
  // is kept within the same moment.
  indexed.sort((a, b) {
    final left = a.$2.time;
    final right = b.$2.time;
    if (left == null && right == null) return a.$1.compareTo(b.$1);
    if (left == null) return 1;
    if (right == null) return -1;
    final byTime = left.compareTo(right);
    return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
  });

  final groups = <AgendaGroup>[];
  for (final entry in indexed.map((pair) => pair.$2)) {
    final time = entry.time;
    final key = time == null
        ? null
        : DateTime(time.year, time.month, time.day, time.hour, time.minute);
    if (groups.isNotEmpty && groups.last.time == key) {
      groups.last.entries.add(entry);
    } else {
      groups.add(AgendaGroup(time: key, entries: [entry]));
    }
  }
  return groups;
}

/// Timeline content area: time, dot, and vertical line on the left; cover and text on the right.
class AgendaSliver extends StatefulWidget {
  const AgendaSliver({
    super.key,
    required this.groups,
    required this.showRating,
    required this.collectedIds,
    required this.onTap,
    required this.onPlatforms,
    this.compact = false,
    this.now = DateTime.now,
  });

  final DateTime Function() now;

  @override
  State<AgendaSliver> createState() => _AgendaSliverState();

  final List<AgendaGroup> groups;
  final bool showRating;
  final Set<int> collectedIds;
  final void Function(BangumiItem item) onTap;

  /// Called when the platform row of an entry is tapped; the page opens the platform list.
  final void Function(AgendaEntry entry) onPlatforms;

  final bool compact;

  static const double _dotRadius = 3.0;
  static const double _lineWidth = 1.5;
  static const double _timeGap = 10;
  static const double _groupGap = 16;
  static const double _cardOuterRadius = 16;
  static const double _cardInnerRadius = 6;

  /// Reference size for time labels.
  static const double _timeFontSize = 22;

  /// Minimum readable size for the pending label.
  static const double _pendingMinFontSize = 11;

  /// Axis footprint: the dot diameter. The line is thinner and adds no extra space.
  static const double _axisWidth = _dotRadius * 2;
  static const Color _reachedColor = Colors.green;

  /// Measures the text width once for the given font size.
  static double _measureWidth(TextScaler scaler, String text, double fontSize) {
    final painter =
        TextPainter(
            textDirection: TextDirection.ltr,
            textScaler: scaler,
            maxLines: 1,
          )
          ..text = TextSpan(
            text: text,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.3,
              // Match rendering: tabular figures keep the width of `23:00` stable and measurable.
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );
    painter.layout();
    return painter.width;
  }

  /// Computes the font size for the time and the pending label so both render equally wide.
  ///
  /// Scales the pending label by its actual text width to match the time width,
  /// adapting to the font and text scaling.
  static (double time, double pending) fontSizes(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final timeWidth = _measureWidth(scaler, '00:00', _timeFontSize);
    final pendingWidth = _measureWidth(scaler, '待定', _timeFontSize);
    if (pendingWidth <= 0) {
      return (_timeFontSize, _timeFontSize);
    }
    final pending = _timeFontSize * timeWidth / pendingWidth;
    return (_timeFontSize, pending.clamp(_pendingMinFontSize, _timeFontSize));
  }

  /// Width of the time column: either text works once both are equally wide.
  ///
  /// Was hard-coded to 62: after the dot and gap only 43px remained, while `22:56`
  /// at 20sp needs 55px, so the text was clipped on the right by its own paragraph
  /// box — looking as if a white block covered part of it.
  static double timeColumnWidth(BuildContext context) =>
      textAreaWidth(context) + _axisWidth + _timeGap;

  /// Width of the text area: the shared right-aligned width for both texts.
  ///
  /// Scaling by font-size ratio only gets "close": font fallback, letter spacing,
  /// and CJK metrics all introduce drift. Here both texts get the same fixed width
  /// and right alignment, so their boxes are necessarily equal.
  static double textAreaWidth(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final (timeSize, pendingSize) = fontSizes(context);
    return math
        .max(
          _measureWidth(scaler, '00:00', timeSize),
          _measureWidth(scaler, '待定', pendingSize),
        )
        .ceilToDouble();
  }
}

class _AgendaSliverState extends State<AgendaSliver>
    with WidgetsBindingObserver {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleTick();
  }

  void _scheduleTick() {
    _timer?.cancel();
    final now = widget.now();
    final nextMinute = DateTime(
      now.year,
      now.month,
      now.day,
      now.hour,
      now.minute + 1,
    );
    _timer = Timer(nextMinute.difference(now), () {
      if (!mounted) return;
      setState(() {});
      _scheduleTick();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      setState(() {});
      _scheduleTick();
    } else if (state != AppLifecycleState.inactive) {
      _timer?.cancel();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final columnWidth = AgendaSliver.timeColumnWidth(context);
    final textWidth = AgendaSliver.textAreaWidth(context);
    final (timeSize, pendingSize) = AgendaSliver.fontSizes(context);
    final now = widget.now();
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(0, 4, widget.compact ? 12 : 16, 16),
      sliver: SliverList.builder(
        itemCount: widget.groups.length,
        itemBuilder: (context, index) => _AgendaGroupRow(
          group: widget.groups[index],
          reached: widget.groups[index].hasReached(now),
          columnWidth: columnWidth,
          textWidth: textWidth,
          timeFontSize: timeSize,
          pendingFontSize: pendingSize,
          showRating: widget.showRating,
          collectedIds: widget.collectedIds,
          onTap: widget.onTap,
          onPlatforms: widget.onPlatforms,
          compact: widget.compact,
          gap: index == widget.groups.length - 1 ? 0 : AgendaSliver._groupGap,
        ),
      ),
    );
  }
}

class _AgendaGroupRow extends StatelessWidget {
  const _AgendaGroupRow({
    required this.group,
    required this.reached,
    required this.columnWidth,
    required this.showRating,
    required this.collectedIds,
    required this.onTap,
    required this.onPlatforms,
    required this.compact,
    required this.gap,
    required this.timeFontSize,
    required this.pendingFontSize,
    required this.textWidth,
  });

  final AgendaGroup group;
  final bool reached;
  final double columnWidth;

  /// Fixed width of the text area: text is truly equal-width only when both are
  /// right-aligned in the same box.
  final double textWidth;
  final bool showRating;
  final Set<int> collectedIds;
  final void Function(BangumiItem item) onTap;
  final void Function(AgendaEntry entry) onPlatforms;
  final bool compact;
  final double gap;

  /// Font sizes already computed for the equal-width target; see [AgendaSliver.fontSizes].
  final double timeFontSize;
  final double pendingFontSize;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final labelColor = reached ? colors.onSurfaceVariant : colors.primary;
    // The line must span the whole group, so the Row height must first be set by
    // the right side; hence IntrinsicHeight: using stretch directly in SliverList
    // would pass unbounded height constraints to the left SizedBox.
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            key: const ValueKey('agenda-axis-column'),
            width: columnWidth,
            child: Stack(
              // Dot and line stay inside the Stack and align via padding instead of
              // negative offsets; negative offsets would be half-clipped by the
              // Stack's default clip.
              children: [
                // The line spans the group height and joins the next group's line,
                // forming a continuous timeline. The right edge is inset by half the
                // line width so the line center lands on the same x as the dot center.
                Positioned(
                  right: AgendaSliver._dotRadius - AgendaSliver._lineWidth / 2,
                  top: 0,
                  bottom: 0,
                  child: Container(
                    key: const ValueKey('agenda-axis-line'),
                    width: AgendaSliver._lineWidth,
                    color: reached
                        ? AgendaSliver._reachedColor
                        : colors.outlineVariant.withValues(alpha: .55),
                  ),
                ),
                // The dot's right edge sits on the Stack's right boundary, so its
                // center lands exactly dotRadius from the right edge — the center of
                // the vertical line.
                Positioned(
                  right: 0,
                  // Vertical centering must follow the first-line height of the text
                  // actually shown in this group: the time and pending labels use
                  // different font sizes, so their line heights differ, and a single
                  // value would noticeably shift the dot away from the text center on
                  // one side.
                  top:
                      _lineHeight(
                            context,
                            group.timeLabel.isEmpty
                                ? pendingFontSize
                                : timeFontSize,
                          ) /
                          2 -
                      AgendaSliver._dotRadius,
                  child: Container(
                    key: const ValueKey('agenda-axis-dot'),
                    width: AgendaSliver._dotRadius * 2,
                    height: AgendaSliver._dotRadius * 2,
                    decoration: BoxDecoration(
                      color: reached
                          ? AgendaSliver._reachedColor
                          : colors.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                Padding(
                  // Right padding equals axis width + gap, so the text never overlaps the axis.
                  padding: const EdgeInsets.only(
                    right: AgendaSliver._axisWidth + AgendaSliver._timeGap,
                  ),
                  // Fixed text width + right alignment: the boxes of both texts are
                  // identical — this is true equal width; a font-size ratio can only
                  // get close.
                  child: SizedBox(
                    width: textWidth,
                    height: _lineHeight(
                      context,
                      group.timeLabel.isEmpty ? pendingFontSize : timeFontSize,
                    ),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: group.timeLabel.isEmpty
                          ? Text(
                              '待定',
                              key: const ValueKey('agenda-axis-pending'),
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: pendingFontSize,
                                height: _timeRowHeightFactor,
                                fontWeight: FontWeight.w600,
                                color: labelColor,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            )
                          : FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerRight,
                              child: Text(
                                group.timeLabel,
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  fontSize: timeFontSize,
                                  height: _timeRowHeightFactor,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: -0.3,
                                  color: labelColor,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(
                left: AgendaSliver._timeGap,
                bottom: gap,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (group.isShared)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: _SharedTimeBadge(count: group.entries.length),
                    ),
                  for (var i = 0; i < group.entries.length; i++) ...[
                    if (i > 0) const SizedBox(height: 4),
                    _AgendaEntryTile(
                      entry: group.entries[i],
                      showRating: showRating,
                      collected: collectedIds.contains(
                        group.entries[i].item.id,
                      ),
                      compact: compact,
                      borderRadius: BorderRadius.vertical(
                        top: Radius.circular(
                          i == 0
                              ? AgendaSliver._cardOuterRadius
                              : AgendaSliver._cardInnerRadius,
                        ),
                        bottom: Radius.circular(
                          i == group.entries.length - 1
                              ? AgendaSliver._cardOuterRadius
                              : AgendaSliver._cardInnerRadius,
                        ),
                      ),
                      onTap: () => onTap(group.entries[i].item),
                      onPlatforms: onPlatforms,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static const double _timeRowHeightFactor = 1.25;

  /// Single-line height at the given font size (text scaling included).
  double _lineHeight(BuildContext context, double fontSize) =>
      MediaQuery.textScalerOf(context).scale(fontSize) * _timeRowHeightFactor;
}

/// "Same moment · N titles" capsule.
class _SharedTimeBadge extends StatelessWidget {
  const _SharedTimeBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: ShapeDecoration(
        color: colors.secondaryContainer.withValues(alpha: 0.7),
        shape: const StadiumBorder(),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.layers_outlined,
            size: 13,
            color: colors.onSecondaryContainer,
          ),
          const SizedBox(width: 4),
          Text(
            '同一时刻 · $count部',
            maxLines: 1,
            style: theme.textTheme.labelMedium?.copyWith(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: colors.onSecondaryContainer,
            ),
          ),
        ],
      ),
    );
  }
}

class _AgendaEntryTile extends StatelessWidget {
  const _AgendaEntryTile({
    required this.entry,
    required this.showRating,
    required this.collected,
    required this.compact,
    required this.borderRadius,
    required this.onTap,
    required this.onPlatforms,
  });

  final AgendaEntry entry;
  final bool showRating;
  final bool collected;
  final bool compact;
  final BorderRadius borderRadius;
  final VoidCallback onTap;

  /// Called when the platform row is tapped; the page opens the platform list.
  final void Function(AgendaEntry entry) onPlatforms;

  static const double _coverWidth = 84;
  static const double _coverHeight = 126;
  static const double _titleFontSize = 15;
  static const double _labelFontSize = 12.5;
  static const double _ratingIconSize = 16;

  /// Metadata row consistent with the old card: "12 episodes · TV · Japan".
  ///
  /// Reuses the same value chain (episode count from info + metaTags/tags);
  /// changing the layout does not change the data source.
  String _supportingText(String title) {
    final episodes = RegExp(
      r'^\s*([1-9]\d*)\s*[话話集](?=\s*(?:[/／]|$))',
    ).firstMatch(entry.item.info);
    final tags = entry.item.metaTags.isNotEmpty
        ? entry.item.metaTags
        : entry.item.tags.map((tag) => tag.name);
    final metadata = <String>[
      if (episodes != null) '${episodes.group(1)} 话',
      ...tags
          .map((name) => name.trim())
          .where((name) => name.isNotEmpty)
          .toSet(),
    ];
    if (metadata.isNotEmpty) return metadata.take(3).join(' · ');
    final originalName = entry.item.name.trim();
    return originalName != title ? originalName : '';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final translatedName = entry.item.nameCn.trim();
    final title = translatedName.isNotEmpty
        ? translatedName
        : entry.item.name.trim();
    final supportingText = _supportingText(title);
    return Material(
      color: colors.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: borderRadius,
        side: collected
            ? BorderSide(color: colors.primary, width: 1.5)
            : BorderSide(
                color: colors.outlineVariant.withValues(alpha: 0.25),
                width: 0.5,
              ),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(compact ? 10 : 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildCover(context),
              SizedBox(width: compact ? 10 : 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontSize: _titleFontSize,
                              fontWeight: FontWeight.w600,
                              height: 1.4,
                              color: collected
                                  ? colors.primary
                                  : colors.onSurface,
                            ),
                          ),
                        ),
                        if (collected) ...[
                          const SizedBox(width: 6),
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(
                              Icons.bookmark_rounded,
                              size: 16,
                              color: colors.primary,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      entry.episodeLine,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: _labelFontSize,
                        height: 1.4,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    if (showRating || supportingText.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _buildRatingRow(context, supportingText),
                    ],
                    const SizedBox(height: 8),
                    _buildPlatformRow(context),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRatingRow(BuildContext context, String supportingText) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final labelStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: _labelFontSize,
      height: 4 / 3,
      color: colors.onSurfaceVariant,
    );
    return Row(
      children: [
        if (showRating) _buildRating(context),
        if (showRating && supportingText.isNotEmpty) const SizedBox(width: 10),
        if (supportingText.isNotEmpty)
          Expanded(
            child: Text(
              supportingText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: labelStyle,
            ),
          ),
      ],
    );
  }

  Widget _buildRating(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final labelStyle = theme.textTheme.labelMedium?.copyWith(
      fontSize: _labelFontSize,
      height: 4 / 3,
    );
    final score = entry.item.ratingScore;
    if (score <= 0) {
      return Text(
        '暂无评分',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: labelStyle?.copyWith(color: colors.onSurfaceVariant),
      );
    }
    final text = score.toStringAsFixed(1);
    return Semantics(
      label: '评分 $text',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.star_rounded,
            size: _ratingIconSize,
            color: colors.tertiary,
          ),
          const SizedBox(width: 4),
          Text(
            text,
            maxLines: 1,
            style: labelStyle?.copyWith(
              color: colors.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// Platform row: shows the first platform and the count; tapping opens the
  /// platform list page.
  ///
  /// Wrapped in its own GestureDetector so tapping it does not trigger the whole
  /// tile's navigation.
  Widget _buildPlatformRow(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = theme.textTheme.bodySmall?.copyWith(
      fontSize: _labelFontSize - .5,
      height: 1.35,
      fontWeight: FontWeight.w500,
      color: colors.onSurfaceVariant,
    );
    final schedule = entry.schedule;
    final primary = schedule?.primary;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onPlatforms(entry),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                primary == null
                    ? Icons.help_outline_rounded
                    : Icons.play_circle_outline_rounded,
                size: _labelFontSize + 1.5,
                color: primary == null
                    ? colors.onSurfaceVariant
                    : colors.primary,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  entry.platformLine,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCover(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final url = entry.item.images['large'] ?? '';
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: const BorderRadius.all(Radius.circular(10)),
          border: Border.all(
            color: colors.outlineVariant.withValues(alpha: 0.3),
            width: 0.5,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(0.5),
          child: ClipRRect(
            borderRadius: const BorderRadius.all(Radius.circular(9.5)),
            child: SizedBox(
              width: _coverWidth,
              height: _coverHeight,
              child: url.isEmpty
                  ? ColoredBox(
                      color: colors.surfaceContainerHighest,
                      child: Icon(
                        Icons.movie_outlined,
                        color: colors.onSurfaceVariant,
                      ),
                    )
                  : NetworkImgLayer(
                      src: url,
                      width: _coverWidth,
                      height: _coverHeight,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
