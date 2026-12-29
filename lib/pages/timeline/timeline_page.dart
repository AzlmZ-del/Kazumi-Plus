import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:flutter_modular/flutter_modular.dart';

import 'package:kazumi/bean/appbar/sys_app_bar.dart';
import 'package:kazumi/bean/dialog/adaptive_bottom_sheet.dart';
import 'package:kazumi/bean/dialog/material_bottom_sheet.dart';
import 'package:kazumi/bean/widget/bangumi_mirror_error_widget.dart';
import 'package:kazumi/bean/widget/content_section.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/bean/widget/state_presentation.dart';
import 'package:kazumi/modules/bangumi/timeline_snapshot.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/pages/timeline/platform_sheet.dart';
import 'package:kazumi/pages/timeline/timeline_agenda.dart';
import 'package:kazumi/pages/timeline/timeline_controller.dart';
import 'package:kazumi/pages/timeline/timeline_week_schedule.dart';
import 'package:kazumi/services/anime_schedule/episode_label_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/anime_season.dart';
import 'package:kazumi/utils/device.dart';

part 'timeline_options.dart';
part 'timeline_week_selector.dart';

class TimelinePage extends StatefulWidget {
  const TimelinePage({super.key, required this.controller});

  final TimelineController controller;

  @override
  State<TimelinePage> createState() => _TimelinePageState();
}

class _TimelinePageState extends State<TimelinePage>
    with WidgetsBindingObserver {
  TimelineController get _controller => widget.controller;
  late final bool _showRating;
  PageStorageBucket _dayOffsets = PageStorageBucket();

  bool _contentLoading = true;
  int _loadGeneration = 0;
  TimelineSnapshot? _published;
  DateTime? _observedDay;

  late final _week = TimelineWeekSchedule(
    selectedSeason: () => _controller.selectedDate,
    buildWeek: (_) => const {},
  );

  @override
  void initState() {
    super.initState();
    _week.start();
    _observedDay = _week.today;
    _week.addListener(_onWeekChanged);
    WidgetsBinding.instance.addObserver(this);
    _controller.snapshots.revision.addListener(_onSnapshotChanged);
    _showRating = GStorage.getSetting(SettingsKeys.showRating);
    unawaited(_prepareContent());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.snapshots.revision.removeListener(_onSnapshotChanged);
    _week.dispose();
    super.dispose();
  }

  Future<void> _prepareContent({
    DateTime? date,
    bool reloadCalendar = false,
  }) async {
    final generation = ++_loadGeneration;
    final selected = date ?? _controller.selectedDate;
    final origin = _controller.snapshots.source;
    if (!mounted) return;
    final retained = _controller.snapshot;
    final cached =
        _controller.snapshots.cached(selected) ??
        (retained != null &&
                retained.source == origin &&
                isSameSeason(retained.season, selected)
            ? retained
            : null);
    setState(() {
      if (_published?.source != origin ||
          (_published != null && !isSameSeason(_published!.season, selected))) {
        _published = null;
      }
      _contentLoading = _published == null && cached == null;
    });
    final loading = _controller.loadSeason(selected, force: reloadCalendar);
    if (cached != null) {
      _controller.publish(cached);
      setState(() => _published = cached);
    }
    await loading;
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      _published = _controller.snapshot;
      _contentLoading = false;
    });
  }

  void _onSnapshotChanged() {
    if (!mounted || _contentLoading) return;
    final snapshot = _controller.snapshots.cached(_controller.selectedDate);
    if (snapshot == null || identical(snapshot, _published)) return;
    _controller.publish(snapshot);
    setState(() => _published = snapshot);
  }

  void _onWeekChanged() {
    if (!mounted || _observedDay == _week.today) return;
    _observedDay = _week.today;
    unawaited(_prepareContent(date: _controller.selectedDate));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_contentLoading && mounted) {
      unawaited(_prepareContent());
    }
  }

  String _seasonLabel(DateTime date) {
    return '${date.year}年${getSeasonStringByMonth(date.month)}季';
  }

  void _showSeasonBottomSheet(BuildContext context) {
    final now = _week.today;
    final years = List.generate(20, (i) => now.year - i);
    showAdaptiveBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      maxHeightFactor: .86,
      builder: (context) => Column(
        children: [
          MaterialBottomSheetHeader(
            title: '放送季度',
            description: '正在查看 ${_seasonLabel(_controller.selectedDate)}',
            onClose: () => Navigator.of(context).pop(),
          ),
          Expanded(
            child: ListView.separated(
              padding: materialBottomSheetContentPadding,
              itemCount: years.length,
              separatorBuilder: (_, _) => const SizedBox(height: 24),
              itemBuilder: (context, index) {
                final year = years[index];
                return ContentSection(
                  title: '$year',
                  padding: const EdgeInsets.all(8),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final columns =
                          MediaQuery.textScalerOf(context).scale(14) > 21
                          ? 2
                          : 4;
                      return Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final month in [1, 4, 7, 10])
                            SizedBox(
                              width:
                                  (constraints.maxWidth - 4 * (columns - 1)) /
                                  columns,
                              child: _seasonButton(
                                context,
                                DateTime(year, month),
                                now,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _seasonButton(BuildContext context, DateTime date, DateTime now) {
    final selected = isSameSeason(_controller.selectedDate, date);
    final colors = Theme.of(context).colorScheme;
    return TextButton(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        backgroundColor: selected
            ? colors.secondaryContainer
            : Colors.transparent,
        foregroundColor: selected
            ? colors.onSecondaryContainer
            : colors.onSurface,
      ),
      onPressed: !date.isAfter(now)
          ? () {
              Navigator.of(context).pop();
              _dayOffsets = PageStorageBucket();
              _prepareContent(date: date);
            }
          : null,
      child: Text('${getSeasonStringByMonth(date.month)}季'),
    );
  }

  void _showOptions() {
    showAdaptiveBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      maxHeightFactor: .8,
      compactLandscapeMaxHeightFactor: 1,
      builder: (_) => _TimelineOptionsSheet(controller: _controller),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 7,
      initialIndex: _week.today.weekday - 1,
      animationDuration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : null,
      child: _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final theme = Theme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrowPortrait =
            constraints.maxWidth < 600 &&
            constraints.maxHeight > constraints.maxWidth;
        final sidePadding = constraints.maxWidth < 600 ? 16.0 : 24.0;
        final contentWidth = (constraints.maxWidth - sidePadding * 2).clamp(
          0.0,
          1280.0,
        );
        final inset = (constraints.maxWidth - contentWidth) / 2;
        final minCardWidth = scaler.scale(16) > 24 ? 440.0 : 340.0;
        final columns = ((contentWidth + 12) / (minCardWidth + 12))
            .floor()
            .clamp(1, 3);
        return Observer(
          builder: (context) {
            final loading = _controller.isLoading || _contentLoading;
            final failed = _controller.isTimeOut;
            final watchingIds = _controller.loadWatchingBangumiIds();
            // Collected (any type) drives the card border highlight and is
            // unrelated to the "watching only" filter.
            final collectedIds = _controller.loadCollectedBangumiIds();
            final calendar = _controller.filterCalendar(watchingIds);
            final today = _week.today;
            final currentSeason = _week.isCurrentSeason;
            final weekHeight = _TimelineWeekSelector.heightFor(scaler) + 16;
            final weekSelector = SafeArea(
              top: false,
              bottom: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(inset, 0, inset, 16),
                child: _TimelineWeekSelector(
                  counts: calendar.map((day) => day.length).toList(),
                  todayIndex: currentSeason ? today.weekday - 1 : null,
                  isLoading: loading || failed,
                ),
              ),
            );
            final content = SafeArea(
              top: false,
              child: loading && calendar.every((day) => day.isEmpty)
                  ? _buildLoading(constraints.maxHeight)
                  : failed
                  ? CustomScrollView(
                      slivers: [
                        SliverPadding(
                          padding: const EdgeInsets.all(24),
                          sliver: SliverToBoxAdapter(
                            child: BangumiMirrorErrorWidget(
                              onRetry: () => _prepareContent(reloadCalendar: true),
                              onSettingsReturned: () {
                                if (mounted) {
                                  unawaited(_prepareContent(reloadCalendar: true));
                                }
                              },
                            ),
                          ),
                        ),
                      ],
                    )
                  : PageStorage(
                      // Cached seasons can replace the list without a loading frame.
                      key: ObjectKey(_dayOffsets),
                      bucket: _dayOffsets,
                      child: TabBarView(
                        children: [
                          for (var day = 0; day < 7; day++)
                            _buildDay(
                              context,
                              day: day,
                              items: calendar[day],
                              watchingIds: watchingIds,
                              collectedIds: collectedIds,
                              columns: columns,
                              inset: inset,
                              compact: narrowPortrait,
                            ),
                        ],
                      ),
                    ),
            );
            return Scaffold(
              appBar: SysAppBar(
                needTopOffset: false,
                toolbarHeight: 72,
                notificationPredicate: narrowPortrait
                    ? (notification) => notification.metrics.axis == Axis.vertical
                    : defaultScrollNotificationPredicate,
                title: narrowPortrait
                    ? _buildSeasonPicker(
                        context,
                        loading: loading,
                        inAppBar: true,
                      )
                    : Text(
                        '时间表',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                actions: [
                  Padding(
                    padding: EdgeInsets.only(
                      right: narrowPortrait ? (isDesktop() ? 8 : inset) : 12,
                    ),
                    child: _TimelineOptionsButton(
                      availableWidth: constraints.maxWidth,
                      sort: _controller.sort,
                      filterCount: _controller.activeFilterCount,
                      onPressed: _showOptions,
                    ),
                  ),
                ],
                bottom: narrowPortrait
                    ? PreferredSize(
                        preferredSize: Size.fromHeight(weekHeight),
                        child: weekSelector,
                      )
                    : null,
              ),
              body: narrowPortrait
                  ? content
                  : NestedScrollView(
                      key: ObjectKey(_dayOffsets),
                      physics: const ClampingScrollPhysics(),
                      scrollBehavior: ScrollConfiguration.of(
                        context,
                      ).copyWith(overscroll: false, scrollbars: false),
                      headerSliverBuilder: (context, innerBoxIsScrolled) => [
                        SliverToBoxAdapter(
                          child: SafeArea(
                            top: false,
                            bottom: false,
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(inset, 8, inset, 20),
                              child: _buildSeasonHeader(
                                context,
                                loading: loading,
                                compact: constraints.maxHeight < 500,
                              ),
                            ),
                          ),
                        ),
                        SliverOverlapAbsorber(
                          handle: NestedScrollView.sliverOverlapAbsorberHandleFor(
                            context,
                          ),
                          sliver: SliverLayoutBuilder(
                            builder: (context, viewport) {
                              final docked = viewport.remainingPaintExtent >
                                  viewport.viewportMainAxisExtent - 1;
                              return SliverPersistentHeader(
                                pinned: true,
                                delegate: _WeekHeaderDelegate(
                                  height: weekHeight,
                                  color: docked
                                      ? theme.colorScheme.surfaceContainer
                                      : theme.scaffoldBackgroundColor,
                                  child: weekSelector,
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                      body: Padding(
                        padding: EdgeInsets.only(top: weekHeight),
                        child: content,
                      ),
                    ),
            );
          },
        );
      },
    );
  }

  Widget _buildLoading(double viewportHeight) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Center loading in the full viewport, including the scroll headers.
        final contentHeight = constraints.maxHeight;
        final headerHeight = viewportHeight - contentHeight;
        final bottomInset = headerHeight.clamp(
          0.0,
          (contentHeight - 48).clamp(0.0, double.infinity),
        );
        return CustomScrollView(
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: EdgeInsets.only(bottom: bottomInset),
                child: const Center(child: LoadingIndicator()),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSeasonPicker(
    BuildContext context, {
    required bool loading,
    bool inAppBar = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = _seasonLabel(_controller.selectedDate);
    final style = inAppBar
        ? theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)
        : theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w500);
    return Semantics(
      label: '切换放送季度，$label',
      button: true,
      enabled: !loading,
      onTap: loading ? null : () => _showSeasonBottomSheet(context),
      excludeSemantics: true,
      child: Tooltip(
        message: '切换放送季度',
        child: InkWell(
          onTap: loading ? null : () => _showSeasonBottomSheet(context),
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: inAppBar ? 1 : null,
                    overflow: inAppBar ? TextOverflow.ellipsis : null,
                    style: style?.copyWith(color: colors.onSurface),
                  ),
                ),
                SizedBox(width: inAppBar ? 4 : 12),
                if (inAppBar)
                  const Icon(Icons.expand_more_rounded)
                else
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: colors.secondaryContainer,
                    foregroundColor: colors.onSecondaryContainer,
                    child: const Icon(Icons.expand_more_rounded, size: 24),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSeasonHeader(
    BuildContext context, {
    required bool loading,
    required bool compact,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final date = _controller.selectedDate;
    final startMonth = ((date.month - 1) ~/ 3) * 3 + 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSeasonPicker(context, loading: loading),
        if (!compact)
          Text(
            loading ? '正在加载放送时间表…' : '$startMonth — ${startMonth + 2} 月 · 每周放送',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  Widget _buildDay(
    BuildContext context, {
    required int day,
    required List<BangumiItem> items,
    required Set<int> watchingIds,
    required Set<int> collectedIds,
    required int columns,
    required double inset,
    required bool compact,
  }) {
    final snapshot = _published;
    final showSchedule =
        snapshot != null &&
        snapshot.isToday(_week.today) &&
        isSameSeason(snapshot.season, _week.today);
    final publishedDate = snapshot?.preparedAt;
    final monday = publishedDate == null
        ? null
        : DateTime(
            publishedDate.year,
            publishedDate.month,
            publishedDate.day - publishedDate.weekday + 1,
          );
    final entries = items.map((item) {
      final schedule = showSchedule && monday != null
          ? TimelineWeekSchedule.lookup(snapshot.week, monday, item.id, day)
          : null;
      final episodeLabel = showSchedule
          ? EpisodeLabelService.resolveLabel(
              snapshot.labels[item.id],
              schedule?.airTime,
              snapshot.fallbackLabels[item.id],
            )
          : null;
      return AgendaEntry(
        item: item,
        schedule: schedule,
        episodeLabel: episodeLabel,
      );
    }).toList();
    final groups = groupAgenda(entries);
    final rawCalendar = _controller.bangumiCalendar;
    final filteredOut = day < rawCalendar.length && rawCalendar[day].isNotEmpty;
    return CustomScrollView(
      key: PageStorageKey('timeline-day-$day'),
      slivers: [
        if (groups.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: inset),
              child: GeneralEmptyState(
                icon: filteredOut
                    ? Icons.filter_alt_off_rounded
                    : Icons.event_available_rounded,
                title: filteredOut ? '没有符合筛选的番剧' : '这一天暂无放送',
                actions: [
                  if (filteredOut)
                    StateActionButton.tonal(
                      onPressed: _controller.clearFilters,
                      text: '清除筛选',
                    ),
                ],
              ),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(inset, 0, 0, 12),
            sliver: AgendaSliver(
              groups: groups,
              showRating: _showRating,
              collectedIds: collectedIds,
              compact: compact,
              onTap: (item) => context.pushNamed('/info/', arguments: item),
              onPlatforms: (entry) => showPlatformSheet(
                context: context,
                item: entry.item,
                schedule: entry.schedule,
              ),
            ),
          ),
      ],
    );
  }
}

class _WeekHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _WeekHeaderDelegate({
    required this.height,
    required this.color,
    required this.child,
  });

  final double height;
  final Color color;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => Material(color: color, shape: AppBarTheme.of(context).shape, child: child);

  @override
  bool shouldRebuild(covariant _WeekHeaderDelegate oldDelegate) =>
      oldDelegate.height != height ||
      oldDelegate.color != color ||
      oldDelegate.child != child;
}
