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
import 'package:kazumi/modules/bangumi/airing_slot.dart';
import 'package:kazumi/modules/bangumi/bangumi_data_snapshot.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/site_schedule.dart';
import 'package:kazumi/pages/timeline/platform_sheet.dart';
import 'package:kazumi/pages/timeline/timeline_agenda.dart';
import 'package:kazumi/pages/timeline/timeline_controller.dart';
import 'package:kazumi/pages/timeline/timeline_week_schedule.dart';
import 'package:kazumi/services/anime_schedule/airing_schedule_service.dart';
import 'package:kazumi/services/anime_schedule/bangumi_data_service.dart';
import 'package:kazumi/services/anime_schedule/episode_label_service.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/anime_season.dart';

part 'timeline_options.dart';
part 'timeline_week_selector.dart';

class TimelinePage extends StatefulWidget {
  const TimelinePage({super.key, required this.controller});

  final TimelineController controller;

  @override
  State<TimelinePage> createState() => _TimelinePageState();
}

class _TimelinePageState extends State<TimelinePage> {
  TimelineController get _controller => widget.controller;
  late final bool _showRating;

  /// Keep the loading surface until all data for the selected day is ready.
  bool _contentLoading = true;
  bool _contentFailed = false;
  bool _contentCommitted = false;
  DateTime? _publishedDate;
  int _loadGeneration = 0;

  static const _missingDataTimeout = Duration(seconds: 8);

  /// Data snapshot frozen when the current page is published.
  Map<int, AiringSlot> _airingSlots = const {};
  Map<int, Map<String, String>?> _publishedLabels = const {};
  Map<int, String> _publishedFallbackLabels = const {};
  Map<int, Map<String, SiteSchedule>> _publishedWeek = const {};
  bool _publishedCurrentSeason = false;

  late final _week = TimelineWeekSchedule(
    selectedSeason: () => _controller.selectedDate,
    buildWeek: BangumiDataService.instance.buildWeek,
  );

  /// Episode label cache: bgmId -> "date -> episode N · title".
  final EpisodeLabelsStore _labels = EpisodeLabelsStore(
    loader: EpisodeLabelService.instance.loadWithEpisodeIndex,
  );

  Map<int, Map<String, String>?> get _episodeLabels =>
      _contentCommitted ? _publishedLabels : _labels.labels;

  late final Future<void> _labelsReady;

  @override
  void initState() {
    super.initState();
    _week.start();
    _week.addListener(_onWeekChanged);
    _labelsReady = EpisodeLabelService.instance.ensureLoaded();
    _showRating = GStorage.getSetting(SettingsKeys.showRating);
    unawaited(_prepareContent());
  }

  List<int> _calendarIds() => [
    for (final day in _controller.bangumiCalendar)
      for (final item in day) item.id,
  ];

  @override
  void dispose() {
    _week.dispose();
    super.dispose();
  }

  /// Publish a complete timeline snapshot for the initial load or season change.
  /// Wait for missing visible data, then freeze labels and airing information.
  Future<void> _prepareContent({
    DateTime? date,
    bool reloadCalendar = false,
  }) async {
    final generation = ++_loadGeneration;
    final selected = date ?? _controller.selectedDate;
    if (!mounted) return;
    _contentCommitted = false;
    _contentFailed = false;
    _publishedDate = null;
    _publishedLabels = const {};
    _publishedFallbackLabels = const {};
    _publishedWeek = const {};
    _publishedCurrentSeason = false;
    if (mounted && generation > 1) {
      setState(() {
        _contentLoading = true;
        _airingSlots = const {};
      });
    } else {
      _contentLoading = true;
      _airingSlots = const {};
    }

    try {
      final scheduleCacheFuture = AiringScheduleService.instance
          .ensureCacheLoaded();
      final platformFuture = _loadWeekSchedule().timeout(
        _missingDataTimeout,
        onTimeout: () => false,
      );
      final calendarFuture =
          !reloadCalendar && _controller.canReuseSeason(selected)
          ? Future<void>.value()
          : _controller.loadSeason(selected);
      await Future.wait([
        calendarFuture,
        platformFuture,
        scheduleCacheFuture,
        _labelsReady,
      ]);
      final hadPlatformCache = await platformFuture;
      if (!mounted || generation != _loadGeneration) return;

      _week.refresh();
      final preparedDate = _week.today;
      final currentSeason = _week.isCurrentSeason;
      final snapshot = BangumiDataService.instance.snapshot;
      final monday = DateTime(
        preparedDate.year,
        preparedDate.month,
        preparedDate.day - preparedDate.weekday + 1,
      );
      final preparedWeek = currentSeason && snapshot != null
          ? _buildPublishedWeek(monday, snapshot: snapshot)
          : <int, Map<String, SiteSchedule>>{};
      final ids = _calendarIds().toSet();
      final labelIds = currentSeason ? ids : <int>{};
      // Keep legacy date labels while upgrading caches that lack the episode index.
      _labels.merge(EpisodeLabelService.instance.cachedLabels(labelIds));
      final airingFuture = currentSeason
          ? _loadAiringSlots(ids.toList())
          : Future.value(const <int, AiringSlot>{});
      final labelsFuture = _labels
          .loadAll(
            EpisodeLabelService.instance.episodeIndexesToRefresh(labelIds),
          )
          .timeout(_missingDataTimeout, onTimeout: () {});
      final results = await Future.wait([airingFuture, labelsFuture]);
      if (!mounted || generation != _loadGeneration) return;

      final airing = results.first as Map<int, AiringSlot>;
      final fallbackLabels = _buildFallbackLabels(
        _controller.bangumiCalendar.expand((day) => day),
        airing,
        preparedDate,
      );
      setState(() {
        _airingSlots = airing;
        _publishedLabels = Map.unmodifiable({
          for (final id in labelIds)
            if (_labels.labels[id] case final labels?)
              id: Map<String, String>.unmodifiable(labels),
        });
        _publishedFallbackLabels = fallbackLabels;
        _publishedDate = preparedDate;
        _publishedWeek = preparedWeek;
        _publishedCurrentSeason = currentSeason;
        _contentLoading = false;
        _contentCommitted = true;
      });
      if (hadPlatformCache && currentSeason) {
        unawaited(BangumiDataService.instance.refreshInBackground());
      }
      // Revalidate service caches without touching this page's published snapshot.
      unawaited(Future.wait(labelIds.map(EpisodeLabelService.instance.load)));
    } catch (error, stackTrace) {
      debugPrint('Timeline: content preparation failed: $error\n$stackTrace');
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _contentFailed = true;
          _contentLoading = false;
          _contentCommitted = false;
        });
      }
    }
  }

  /// Load the local platform snapshot; stale network refresh starts after publish.
  Future<bool> _loadWeekSchedule() async {
    final snapshot = await BangumiDataService.instance.ensureLoaded();
    if (snapshot == null) {
      await BangumiDataService.instance.refreshInBackground().timeout(
        _missingDataTimeout,
        onTimeout: () {},
      );
      if (mounted) _week.refresh();
      return false;
    }
    if (mounted) _week.refresh();
    return true;
  }

  Map<int, Map<String, SiteSchedule>> _buildPublishedWeek(
    DateTime monday, {
    BangumiDataSnapshot? snapshot,
  }) => snapshot == null
      ? const {}
      : {
          for (final entry
              in BangumiDataService.instance
                  .buildWeek(monday, fromSnapshot: snapshot)
                  .entries)
            entry.key: Map<String, SiteSchedule>.unmodifiable({
              for (final day in entry.value.entries)
                day.key: SiteSchedule(
                  airTime: day.value.airTime,
                  platforms: List.unmodifiable(day.value.platforms),
                ),
            }),
        };

  Map<int, String> _buildFallbackLabels(
    Iterable<BangumiItem> items,
    Map<int, AiringSlot> airing,
    DateTime now,
  ) {
    final labels = <int, String>{};
    for (final item in items) {
      final label = EpisodeLabelService.instance.fallbackLabelFor(
        item.id,
        episode: airing[item.id]?.episode,
        now: now,
      );
      if (label != null) labels[item.id] = label;
    }
    return Map.unmodifiable(labels);
  }

  Future<Map<int, AiringSlot>> _loadAiringSlots(List<int> bgmIds) async {
    if (bgmIds.isEmpty) return const {};
    final cached = await AiringScheduleService.instance
        .resolveCachedLatestAsync(bgmIds);
    if (cached.length == bgmIds.toSet().length) return cached;
    return AiringScheduleService.instance
        .resolveLatest(bgmIds)
        .timeout(_missingDataTimeout, onTimeout: () => cached);
  }

  void _onWeekChanged() {
    if (!mounted || _contentLoading) return;
    if (_contentCommitted) {
      final today = DateTime(
        _week.today.year,
        _week.today.month,
        _week.today.day,
      );
      if (today == _publishedDate) return;
      unawaited(_prepareContent(date: _controller.selectedDate));
      return;
    }
    setState(() {});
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
              // Refetch the schedule after switching seasons; only switching back
              // to the current season actually issues a request.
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
            final failed = _controller.isTimeOut || _contentFailed;
            final watchingIds = _controller.loadWatchingBangumiIds();
            // Collected (any type) drives the card border highlight and is
            // unrelated to the "watching only" filter.
            final collectedIds = _controller.loadCollectedBangumiIds();
            final calendar = _controller.filterCalendar(watchingIds);
            final today = _week.today;
            final currentSeason = _week.isCurrentSeason;
            final seasonHeader = narrowPortrait
                ? null
                : _buildSeasonHeader(
                    context,
                    loading: loading,
                    compact: constraints.maxHeight < 500,
                  );
            // With the toolbar squeezed to 50, only 8 remains below the button;
            // adding 4 top padding here keeps "button bottom edge -> week bar"
            // at 12, consistent with the card spacing.
            final weekHeight = _TimelineWeekSelector.heightFor(scaler) + 16;
            final weekSelector = Padding(
              padding: EdgeInsets.fromLTRB(inset, 4, inset, 12),
              child: _TimelineWeekSelector(
                counts: calendar.map((day) => day.length).toList(),
                todayIndex: currentSeason ? today.weekday - 1 : null,
                isLoading: loading || failed,
              ),
            );
            return Scaffold(
              appBar: SysAppBar(
                needTopOffset: false,
                // Button height 34, toolbar height 50 -> 8 above and below.
                // This padding sets both the space above the button and the
                // distance from the button to the week bar.
                toolbarHeight: 50,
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
                    padding: const EdgeInsets.only(right: 12),
                    child: _TimelineOptionsButton(
                      availableWidth: constraints.maxWidth,
                      sort: _controller.sort,
                      filterCount: _controller.activeFilterCount,
                      onPressed: _showOptions,
                    ),
                  ),
                ],
              ),
              body: SafeArea(
                top: false,
                child: LayoutBuilder(
                  builder: (context, viewport) => NestedScrollView(
                    // Keep the outer viewport clamped and unstretched so tabs stay fixed.
                    physics: const ClampingScrollPhysics(),
                    scrollBehavior: ScrollConfiguration.of(
                      context,
                    ).copyWith(overscroll: false, scrollbars: false),
                    headerSliverBuilder: (context, innerBoxIsScrolled) => [
                      if (seasonHeader != null)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(inset, 8, inset, 20),
                            child: seasonHeader,
                          ),
                        ),
                      SliverOverlapAbsorber(
                        handle: NestedScrollView.sliverOverlapAbsorberHandleFor(
                          context,
                        ),
                        sliver: SliverPersistentHeader(
                          pinned: true,
                          delegate: _WeekHeaderDelegate(
                            height: weekHeight,
                            color: theme.scaffoldBackgroundColor,
                            child: weekSelector,
                          ),
                        ),
                      ),
                    ],
                    body: loading
                        ? _buildLoading(viewport.maxHeight, weekHeight)
                        : failed
                        ? _TimelineScrollView(
                            slivers: [
                              SliverPadding(
                                padding: const EdgeInsets.all(24),
                                sliver: SliverToBoxAdapter(
                                  child: BangumiMirrorErrorWidget(
                                    onRetry: () {
                                      _prepareContent(reloadCalendar: true);
                                    },
                                    onSettingsReturned: () {
                                      if (mounted) setState(() {});
                                    },
                                  ),
                                ),
                              ),
                            ],
                          )
                        : TabBarView(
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
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildLoading(double viewportHeight, double overlapHeight) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Center loading in the full viewport, including the scroll headers.
        final contentHeight = (constraints.maxHeight - overlapHeight).clamp(
          0.0,
          double.infinity,
        );
        final headerHeight = viewportHeight - contentHeight;
        final bottomInset = headerHeight.clamp(
          0.0,
          (contentHeight - 48).clamp(0.0, double.infinity),
        );
        return _TimelineScrollView(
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
    bool compact = false,
    bool inAppBar = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = _seasonLabel(_controller.selectedDate);
    final style = inAppBar
        ? theme.textTheme.titleMedium
        : compact || MediaQuery.textScalerOf(context).scale(16) > 24
        ? theme.textTheme.titleLarge
        : theme.textTheme.headlineMedium;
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
            // Zero vertical padding: the overall height comes from the text line
            // height (about 34), aligning with the "popularity first" button on the right.
            padding: EdgeInsets.zero,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: inAppBar ? 1 : null,
                    overflow: inAppBar ? TextOverflow.ellipsis : null,
                    style: style?.copyWith(
                      color: colors.onSurface,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                SizedBox(width: inAppBar ? 2 : 6),
                if (inAppBar)
                  const Icon(Icons.expand_more_rounded, size: 18)
                else
                  CircleAvatar(
                    radius: 13,
                    backgroundColor: colors.secondaryContainer,
                    foregroundColor: colors.onSecondaryContainer,
                    child: const Icon(Icons.expand_more_rounded, size: 18),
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
        _buildSeasonPicker(context, loading: loading, compact: compact),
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
    final showSchedule = _contentCommitted
        ? _publishedCurrentSeason
        : _week.isCurrentSeason;
    final publishedDate = _publishedDate;
    final monday = publishedDate == null
        ? null
        : DateTime(
            publishedDate.year,
            publishedDate.month,
            publishedDate.day - publishedDate.weekday + 1,
          );
    final entries = items.map((item) {
      final schedule = !showSchedule
          ? null
          : _contentCommitted && monday != null
          ? TimelineWeekSchedule.lookup(_publishedWeek, monday, item.id, day)
          : _week.scheduleFor(item.id, day);
      final episodeLabel = showSchedule
          ? EpisodeLabelService.resolveLabel(
              _episodeLabels[item.id],
              schedule?.airTime,
              _contentCommitted ? _publishedFallbackLabels[item.id] : null,
            )
          : null;
      return AgendaEntry(
        item: item,
        schedule: schedule,
        episodeLabel: episodeLabel,
        fallbackEpisode: showSchedule ? _airingSlots[item.id]?.episode : null,
      );
    }).toList();
    final groups = groupAgenda(entries);
    final rawCalendar = _controller.bangumiCalendar;
    final filteredOut = day < rawCalendar.length && rawCalendar[day].isNotEmpty;
    return _TimelineScrollView(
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

class _TimelineScrollView extends StatelessWidget {
  const _TimelineScrollView({super.key, required this.slivers});

  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: [
        SliverOverlapInjector(
          handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
        ),
        ...slivers,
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
  ) => ColoredBox(color: color, child: child);

  @override
  bool shouldRebuild(covariant _WeekHeaderDelegate oldDelegate) =>
      oldDelegate.height != height ||
      oldDelegate.color != color ||
      oldDelegate.child != child;
}
