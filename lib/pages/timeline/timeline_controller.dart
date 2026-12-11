import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/timeline_snapshot.dart';
import 'package:kazumi/services/anime_schedule/timeline_snapshot_service.dart';
import 'package:kazumi/utils/anime_season.dart';
import 'package:kazumi/repositories/collect_repository.dart';
import 'package:kazumi/modules/collect/collect_type.dart';

import 'package:kazumi/services/logging/logger.dart';
import 'package:mobx/mobx.dart';

part 'timeline_controller.g.dart';

enum TimelineSort { popularity, rating, defaultOrder }

class TimelineController = _TimelineController with _$TimelineController;

abstract class _TimelineController with Store {
  _TimelineController(
    this._collectRepository, {
    TimelineSnapshotService? snapshots,
  }) : snapshots = snapshots ?? TimelineSnapshotService.instance;

  final ICollectRepository _collectRepository;
  final TimelineSnapshotService snapshots;

  @observable
  ObservableList<List<BangumiItem>> bangumiCalendar =
      ObservableList<List<BangumiItem>>();

  @readonly
  DateTime _selectedDate = DateTime.now();

  @observable
  bool isLoading = false;

  @observable
  bool isTimeOut = false;

  @observable
  late bool notShowAbandonedBangumis = _collectRepository
      .getTimelineNotShowAbandonedBangumis();

  @observable
  late bool notShowWatchedBangumis = _collectRepository
      .getTimelineNotShowWatchedBangumis();

  @observable
  late bool onlyShowWatchingBangumis = _collectRepository
      .getTimelineOnlyShowWatchingBangumis();

  @readonly
  TimelineSort _sort = TimelineSort.popularity;

  TimelineSnapshot? snapshot;
  Object? loadError;
  int _generation = 0;

  bool canReuseSeason(DateTime date) =>
      snapshot != null &&
      isSameSeason(date, snapshot!.season) &&
      snapshot!.source == snapshots.source &&
      snapshot!.isFresh(DateTime.now());

  @action
  Future<void> loadSeason(DateTime date, {bool force = false}) async {
    final generation = ++_generation;
    final origin = snapshots.source;
    _selectedDate = date;
    if (snapshot != null &&
        (!isSameSeason(snapshot!.season, date) || snapshot!.source != origin)) {
      snapshot = null;
      bangumiCalendar.clear();
    }
    isLoading = snapshot == null;
    isTimeOut = false;
    loadError = null;
    try {
      final result = await snapshots.load(date, force: force);
      if (generation != _generation || origin != snapshots.source) return;
      publish(result);
    } catch (error, stackTrace) {
      if (generation != _generation) return;
      loadError = error;
      isTimeOut = snapshot == null;
      KazumiLogger().e(
        'Timeline: loading season failed',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      if (generation == _generation) isLoading = false;
    }
  }

  void publish(TimelineSnapshot value) {
    if (!isSameSeason(value.season, _selectedDate) ||
        value.source != snapshots.source) {
      return;
    }
    runInAction(() {
      snapshot = value;
      bangumiCalendar
        ..clear()
        ..addAll(value.calendar.map((day) => day.toList()));
      changeSort(_sort);
      isTimeOut = false;
      loadError = null;
    });
  }

  @action
  void changeSort(TimelineSort sort) {
    _sort = sort;
    final Comparator<BangumiItem> compare = switch (sort) {
      TimelineSort.popularity => (a, b) => b.votes.compareTo(a.votes),
      TimelineSort.rating => (a, b) => b.ratingScore.compareTo(a.ratingScore),
      TimelineSort.defaultOrder => (a, b) => a.id.compareTo(b.id),
    };
    final resBangumiCalendar = bangumiCalendar.toList();
    for (final dayList in resBangumiCalendar) {
      dayList.sort(compare);
    }
    bangumiCalendar.clear();
    bangumiCalendar.addAll(resBangumiCalendar);
  }

  @action
  Future<void> setNotShowAbandonedBangumis(bool value) async {
    notShowAbandonedBangumis = value;
    await _collectRepository.updateTimelineNotShowAbandonedBangumis(value);
  }

  @action
  Future<void> setNotShowWatchedBangumis(bool value) async {
    notShowWatchedBangumis = value;
    await _collectRepository.updateTimelineNotShowWatchedBangumis(value);
  }

  @action
  Future<void> setOnlyShowWatchingBangumis(bool value) async {
    onlyShowWatchingBangumis = value;
    await _collectRepository.updateTimelineOnlyShowWatchingBangumis(value);
  }

  Set<int> loadWatchingBangumiIds() {
    return _collectRepository.getBangumiIdsByType(CollectType.watching);
  }

  /// IDs of collected bangumi (any collect type, including watching/wish/watched/on-hold/dropped).
  ///
  /// The timeline uses this for card border highlights; it is unrelated to the
  /// "watching only" filter.
  Set<int> loadCollectedBangumiIds() {
    return _collectRepository.getBangumiIdsByTypes(
      CollectType.values.where((type) => type.isCollected).toList(),
    );
  }

  int get activeFilterCount => [
    onlyShowWatchingBangumis,
    notShowWatchedBangumis,
    notShowAbandonedBangumis,
  ].where((enabled) => enabled).length;

  List<List<BangumiItem>> filterCalendar(Set<int> watchingIds) {
    final abandonedIds = notShowAbandonedBangumis
        ? _collectRepository.getBangumiIdsByType(CollectType.abandoned)
        : <int>{};
    final watchedIds = notShowWatchedBangumis
        ? _collectRepository.getBangumiIdsByType(CollectType.watched)
        : <int>{};
    final onlyWatching = onlyShowWatchingBangumis;
    return List.generate(7, (day) {
      if (day >= bangumiCalendar.length) return <BangumiItem>[];
      return bangumiCalendar[day]
          .where(
            (item) =>
                !abandonedIds.contains(item.id) &&
                !watchedIds.contains(item.id) &&
                (!onlyWatching || watchingIds.contains(item.id)),
          )
          .toList();
    });
  }

  @action
  Future<void> clearFilters() async {
    await Future.wait([
      setNotShowAbandonedBangumis(false),
      setNotShowWatchedBangumis(false),
      setOnlyShowWatchingBangumis(false),
    ]);
  }
}
