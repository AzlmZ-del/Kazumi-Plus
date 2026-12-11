import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/bangumi/bangumi_data_snapshot.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/site_schedule.dart';
import 'package:kazumi/modules/bangumi/timeline_snapshot.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/services/anime_schedule/bangumi_data_service.dart';
import 'package:kazumi/services/anime_schedule/episode_label_service.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/bangumi_acceleration.dart';
import 'package:kazumi/services/network/rules_mirror.dart';
import 'package:kazumi/utils/anime_season.dart';
import 'package:path_provider/path_provider.dart';

class TimelineSnapshotService {
  TimelineSnapshotService({
    required Future<List<List<BangumiItem>>> Function(DateTime) loadCalendar,
    required Future<BangumiDataSnapshot?> Function() loadPlatforms,
    required Future<Map<String, String>?> Function(int) loadLabels,
    required String? Function(int, DateTime) fallbackLabel,
    required Map<int, Map<String, SiteSchedule>> Function(
      DateTime,
      BangumiDataSnapshot,
    )
    buildWeek,
    required String Function() source,
    Future<void> Function()? loadLabelCache,
    Future<BangumiDataSnapshot?> Function()? reloadPlatforms,
    bool Function()? platformsFresh,
    Future<File> Function(String)? cacheFile,
    DateTime Function() now = DateTime.now,
  }) : _loadCalendar = loadCalendar,
       _loadPlatforms = loadPlatforms,
       _loadLabels = loadLabels,
       _fallbackLabel = fallbackLabel,
       _buildWeek = buildWeek,
       _source = source,
       _loadLabelCache = loadLabelCache,
       _reloadPlatforms = reloadPlatforms,
       _platformsFresh = platformsFresh,
       _cacheFile = cacheFile,
       _now = now;

  static final instance = TimelineSnapshotService(
    loadCalendar: _fetchCalendar,
    loadPlatforms: () => BangumiDataService.instance.prepare(),
    reloadPlatforms: () => BangumiDataService.instance.prepare(force: true),
    loadLabels: EpisodeLabelService.instance.loadWithEpisodeIndex,
    fallbackLabel: (id, day) =>
        EpisodeLabelService.instance.fallbackLabelFor(id, now: day),
    buildWeek: (monday, data) =>
        BangumiDataService.instance.buildWeek(monday, fromSnapshot: data),
    source: () =>
        '${BangumiAcceleration.current.name}:${RulesMirror.current.name}',
    loadLabelCache: EpisodeLabelService.instance.ensureLoaded,
    platformsFresh: () => BangumiDataService.instance.isFresh,
    cacheFile: _file,
  );

  final Future<List<List<BangumiItem>>> Function(DateTime) _loadCalendar;
  final Future<BangumiDataSnapshot?> Function() _loadPlatforms;
  final Future<Map<String, String>?> Function(int) _loadLabels;
  final String? Function(int, DateTime) _fallbackLabel;
  final Map<int, Map<String, SiteSchedule>> Function(
    DateTime,
    BangumiDataSnapshot,
  )
  _buildWeek;
  final String Function() _source;
  final Future<void> Function()? _loadLabelCache;
  final Future<BangumiDataSnapshot?> Function()? _reloadPlatforms;
  final bool Function()? _platformsFresh;
  final Future<File> Function(String)? _cacheFile;
  final DateTime Function() _now;
  final _snapshots = <String, TimelineSnapshot>{};
  final _restoring = <String, Future<TimelineSnapshot?>>{};
  final _refreshing = <String, Future<TimelineSnapshot>>{};
  final _attemptedAt = <String, DateTime>{};
  final revision = ValueNotifier<int>(0);
  String? _activeSource;
  int _generation = 0;

  String get source {
    final value = '${_source()}:${_now().timeZoneOffset.inMinutes}';
    if (_activeSource != value) {
      _activeSource = value;
      _generation++;
    }
    return value;
  }

  String _key(DateTime date, String origin) =>
      '${date.year}-${(date.month - 1) ~/ 3}:$origin';

  TimelineSnapshot? cached(DateTime date) => _snapshots[_key(date, source)];

  Future<TimelineSnapshot> load(DateTime date, {bool force = false}) async {
    final origin = source;
    final generation = _generation;
    final key = _key(date, origin);
    final cached =
        _snapshots[key] ??
        await (_restoring[key] ??= _restore(key).whenComplete(() {
          _restoring.remove(key);
        }));
    _checkSource(origin, generation);
    if (cached != null && !force) {
      if (!cached.isFresh(_now())) _refreshQuietly(date, origin);
      return cached;
    }
    try {
      return await _refresh(date, origin, force: force);
    } catch (_) {
      if (cached != null && source == origin && generation == _generation) {
        return cached;
      }
      rethrow;
    }
  }

  Future<void> warmUp() async {
    try {
      await load(_now());
    } catch (error) {
      KazumiLogger().w('Timeline: preload failed', error: error);
    }
  }

  void _refreshQuietly(DateTime date, String origin) {
    final key = _key(date, origin);
    final previous = _attemptedAt[key];
    final now = _now();
    if (previous != null &&
        !previous.isAfter(now) &&
        previous.year == now.year &&
        previous.month == now.month &&
        previous.day == now.day) {
      return;
    }
    unawaited(
      _refresh(date, origin).then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          KazumiLogger().w(
            'Timeline: background preparation failed',
            error: error,
          );
        },
      ),
    );
  }

  Future<TimelineSnapshot> _refresh(
    DateTime date,
    String origin, {
    bool force = false,
  }) {
    final started = _now();
    final generation = _generation;
    final key =
        '${_key(date, origin)}:${started.year}-${started.month}-${started.day}:$generation';
    final existing = _refreshing[key];
    if (existing != null) return existing;
    late final Future<TimelineSnapshot> pending;
    pending = _prepare(date, origin, generation, started, force).whenComplete(
      () {
        if (identical(_refreshing[key], pending)) _refreshing.remove(key);
      },
    );
    return _refreshing[key] = pending;
  }

  void _checkSource(String origin, int generation) {
    if (source != origin || generation != _generation) {
      throw StateError('Timeline source changed during preparation');
    }
  }

  void _checkCurrent(String origin, int generation, DateTime started) {
    _checkSource(origin, generation);
    final now = _now();
    if (started.year != now.year ||
        started.month != now.month ||
        started.day != now.day) {
      throw StateError('Timeline day changed during preparation');
    }
  }

  Future<TimelineSnapshot> _prepare(
    DateTime date,
    String origin,
    int generation,
    DateTime started,
    bool force,
  ) async {
    final key = _key(date, origin);
    _attemptedAt[key] = started;
    final season = DateTime(date.year, ((date.month - 1) ~/ 3) * 3 + 1);
    final current = isSameSeason(season, started);
    final stopwatch = Stopwatch()..start();
    KazumiLogger().i(
      'Timeline: preparing season=${season.year}-${season.month} source=$origin',
      forceLog: true,
    );
    try {
      final platformFuture = current
          ? _platformsOrNull(force)
          : Future<BangumiDataSnapshot?>.value();
      final unavailable = <int>{};
      final labels = <int, Map<String, String>>{};
      final fallback = <int, String>{};
      Future<List<List<BangumiItem>>> prepareCalendar() async {
        final calendar = await _loadCalendar(season);
        _checkCurrent(origin, generation, started);
        if (calendar.length != 7) {
          throw const FormatException('Calendar must contain seven days');
        }
        if (!current) return calendar;
        if (_loadLabelCache != null) {
          try {
            await _loadLabelCache();
          } catch (error) {
            KazumiLogger().w(
              'Timeline: episode cache read failed',
              error: error,
            );
          }
        }
        _checkCurrent(origin, generation, started);
        final ids = calendar
            .expand((day) => day)
            .map((item) => item.id)
            .toSet();
        await Future.wait<void>(
          ids.map((id) async {
            try {
              final result = await _loadLabels(id);
              if (result == null) {
                unavailable.add(id);
              } else {
                labels[id] = result;
                final value = _fallbackLabel(id, started);
                if (value != null) fallback[id] = value;
              }
            } catch (error) {
              unavailable.add(id);
              KazumiLogger().w(
                'Timeline: episode preparation failed id=$id',
                error: error,
              );
            }
          }),
        );
        return calendar;
      }

      final results = await Future.wait<Object?>([
        prepareCalendar(),
        platformFuture,
      ], eagerError: true);
      _checkCurrent(origin, generation, started);
      final calendar = results[0] as List<List<BangumiItem>>;
      final platform = results[1] as BangumiDataSnapshot?;
      final hasItems = calendar.any((day) => day.isNotEmpty);
      final monday = DateTime(
        started.year,
        started.month,
        started.day - started.weekday + 1,
      );
      final snapshot = TimelineSnapshot(
        season: season,
        source: origin,
        preparedAt: _now(),
        calendar: calendar,
        labels: labels,
        fallbackLabels: fallback,
        week: platform == null ? const {} : _buildWeek(monday, platform),
        unavailableLabels: unavailable,
        platformsAvailable:
            !current ||
            !hasItems ||
            (platform != null && (_platformsFresh?.call() ?? true)),
      );
      final previous = _snapshots[key];
      if (!snapshot.complete && previous != null) return previous;
      if (snapshot.complete) {
        await _save(key, snapshot, generation, started);
        _checkCurrent(origin, generation, started);
        _snapshots[key] = snapshot;
        revision.value++;
      }
      KazumiLogger().i(
        'Timeline: prepared complete=${snapshot.complete} items=${calendar.expand((day) => day).length} missingLabels=${unavailable.length} elapsed=${stopwatch.elapsedMilliseconds}ms',
        forceLog: true,
      );
      return snapshot;
    } catch (error, stack) {
      KazumiLogger().e(
        'Timeline: preparation failed season=${season.year}-${season.month} elapsed=${stopwatch.elapsedMilliseconds}ms error=$error stack=${stack.toString().split('\n').take(6).join(' | ')}',
      );
      rethrow;
    }
  }

  Future<BangumiDataSnapshot?> _platformsOrNull(bool force) async {
    try {
      return await (force && _reloadPlatforms != null
          ? _reloadPlatforms()
          : _loadPlatforms());
    } catch (error) {
      KazumiLogger().w('Timeline: platform preparation failed', error: error);
      return null;
    }
  }

  Future<TimelineSnapshot?> _restore(String key) async {
    if (_cacheFile == null) return null;
    try {
      final file = await _cacheFile(key);
      if (!await file.exists()) return null;
      final snapshot = TimelineSnapshot.decode(await file.readAsString());
      if (snapshot == null || _key(snapshot.season, snapshot.source) != key) {
        return null;
      }
      _snapshots.putIfAbsent(key, () => snapshot);
      return _snapshots[key];
    } catch (error) {
      KazumiLogger().w('Timeline: snapshot read failed', error: error);
      return null;
    }
  }

  Future<void> _save(
    String key,
    TimelineSnapshot snapshot,
    int generation,
    DateTime started,
  ) async {
    if (_cacheFile == null) return;
    File? temporary;
    try {
      final file = await _cacheFile(key);
      _checkCurrent(snapshot.source, generation, started);
      temporary = File(
        '${file.path}.$generation.${started.microsecondsSinceEpoch}.tmp',
      );
      await temporary.writeAsString(snapshot.encode(), flush: true);
      _checkCurrent(snapshot.source, generation, started);
      // Keep the validation and replacement in one event-loop turn.
      temporary.renameSync(file.path);
    } catch (error) {
      _checkCurrent(snapshot.source, generation, started);
      KazumiLogger().w('Timeline: snapshot write failed', error: error);
    } finally {
      if (temporary != null && temporary.existsSync()) temporary.deleteSync();
    }
  }

  static Future<File> _file(String key) async {
    final support = await getApplicationSupportDirectory();
    final directory = Directory('${support.path}/anime_schedule');
    await directory.create(recursive: true);
    return File(
      '${directory.path}/timeline_${sha256.convert(utf8.encode(key))}.json',
    );
  }

  static Future<List<List<BangumiItem>>> _fetchCalendar(DateTime season) async {
    final route = BangumiAcceleration.current;
    if (isSameSeason(season, DateTime.now())) {
      return BangumiApi.getCalendar(throwOnError: true, acceleration: route);
    }
    final range = AnimeSeason(season).toSeasonStartAndEnd();
    if (route == BangumiAcceleration.mirror) {
      return BangumiApi.getBangumiMirrorSeasonCalendar(
        range,
        throwOnError: true,
        acceleration: route,
      );
    }
    final calendar = List.generate(7, (_) => <BangumiItem>[]);
    for (var page = 0; page < 4; page++) {
      final result = await BangumiApi.getCalendarBySearch(
        range,
        20,
        page * 20,
        throwOnError: true,
        acceleration: route,
      );
      for (var day = 0; day < 7; day++) {
        calendar[day].addAll(result[day]);
      }
    }
    return calendar;
  }
}
