import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:kazumi/modules/bangumi/airing_slot.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/services/anime_schedule/bgm_anilist_map.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:path_provider/path_provider.dart';

/// mediaId_in silently degrades into a full-table query above roughly 3 IDs,
/// hence the GraphQL aliases.
class AiringScheduleService {
  AiringScheduleService._() : _fetchChunkOverride = null;

  @visibleForTesting
  AiringScheduleService.inMemory({
    required Future<int> Function(List<int>) fetchChunk,
  }) : _fetchChunkOverride = fetchChunk;

  final Future<int> Function(List<int>)? _fetchChunkOverride;

  static final AiringScheduleService instance = AiringScheduleService._();

  static const String _endpoint = 'https://graphql.anilist.co';

  static const int _chunkSize = 50;

  /// Avoid 429.
  static const Duration _minInterval = Duration(milliseconds: 800);

  static const int _maxRetry = 3;

  final Map<int, SeasonSchedule> _schedules = {};

  final Set<int> _inFlight = {};
  final Map<int, Completer<void>> _fetchCompleters = {};

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  Future<void>? _warmUpFuture;

  Future<void>? _loadFuture;

  Future<void>? _saveFuture;

  /// Schedules occasionally get rescheduled; 14 days as the fallback.
  static const Duration _cacheTtl = Duration(days: 14);

  DateTime _lastRequest = DateTime.fromMillisecondsSinceEpoch(0);

  Map<int, SeasonSchedule> get schedules => Map.unmodifiable(_schedules);

  SeasonSchedule? cached(int anilistId) => _schedules[anilistId];

  Future<File> _cacheFile() async {
    final dir = await getApplicationSupportDirectory();
    final target = Directory('${dir.path}/anime_schedule');
    if (!target.existsSync()) {
      await target.create(recursive: true);
    }
    return File('${target.path}/airing_schedules.json');
  }

  /// Read once per process; on cold start it lets the first frame carry chips
  /// already.
  Future<void> ensureCacheLoaded() {
    final existing = _loadFuture;
    if (existing != null) return existing;
    return _loadFuture = _loadFromDisk();
  }

  Future<void> warmUpMissing(List<int> bgmIds) async {
    if (bgmIds.isEmpty) return;
    await ensureCacheLoaded();
    await BgmAniListMap.ensureLoaded();
    final missing = <int>[];
    for (final bgmId in bgmIds) {
      final anilistId = BgmAniListMap.lookup(bgmId);
      if (anilistId != null && !_schedules.containsKey(anilistId)) {
        missing.add(anilistId);
      }
    }
    await fetch(missing);
  }

  Future<void> _loadFromDisk() async {
    try {
      final file = await _cacheFile();
      if (!await file.exists()) return;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final version = decoded['version'];
      if (version != 1) return;
      final savedAtMs = decoded['savedAt'];
      if (savedAtMs is! int) return;
      final savedAt = DateTime.fromMillisecondsSinceEpoch(savedAtMs);
      if (DateTime.now().difference(savedAt) > _cacheTtl) {
        KazumiLogger().i('AiringScheduleService: 磁盘缓存已过期，忽略');
        return;
      }
      final schedules = decoded['schedules'];
      if (schedules is! Map<String, dynamic>) return;

      var restored = 0;
      schedules.forEach((key, value) {
        final anilistId = int.tryParse(key);
        if (anilistId == null || value is! Map<String, dynamic>) return;
        final rawSlots = value['slots'];
        if (rawSlots is! List) return;
        final slots = <AiringSlot>[];
        for (final item in rawSlots) {
          if (item is! Map) continue;
          final slot = AiringSlot.fromJson(item.cast<String, dynamic>());
          if (slot != null) slots.add(slot);
        }
        if (slots.isEmpty) return;
        slots.sort((a, b) => a.episode.compareTo(b.episode));
        _schedules[anilistId] = SeasonSchedule(
          anilistId: anilistId,
          slots: slots,
        );
        restored++;
      });
      if (restored > 0) {
        KazumiLogger().i('AiringScheduleService: 从磁盘恢复 $restored 部番排期');
        revision.value++;
      }
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'AiringScheduleService: 读取磁盘缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Serialized to avoid concurrent writes corrupting the file.
  Future<void> _persist() {
    final existing = _saveFuture;
    if (existing != null) {
      return _saveFuture = existing.then((_) => _writeToDisk());
    }
    return _saveFuture = _writeToDisk();
  }

  Future<void> _writeToDisk() async {
    try {
      final payload = <String, dynamic>{
        'version': 1,
        'savedAt': DateTime.now().millisecondsSinceEpoch,
        'schedules': {
          for (final entry in _schedules.entries)
            '${entry.key}': {
              'slots': [for (final slot in entry.value.slots) slot.toJson()],
            },
        },
      };
      final file = await _cacheFile();
      await file.writeAsString(jsonEncode(payload));
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'AiringScheduleService: 写磁盘缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<int> fetch(List<int> anilistIds) async {
    final ids = anilistIds.toSet().where((id) => !_schedules.containsKey(id));
    final pending = <int>[];
    final waiting = <Future<void>>[];
    for (final id in ids) {
      if (_inFlight.add(id)) {
        pending.add(id);
        _fetchCompleters[id] = Completer<void>();
      } else {
        final inFlight = _fetchCompleters[id];
        if (inFlight != null) waiting.add(inFlight.future);
      }
    }

    var written = 0;
    final remaining = pending.toSet();
    try {
      for (var i = 0; i < pending.length; i += _chunkSize) {
        final chunk = pending.sublist(
          i,
          i + _chunkSize > pending.length ? pending.length : i + _chunkSize,
        );
        written +=
            await (_fetchChunkOverride?.call(chunk) ?? _fetchChunk(chunk));
        remaining.removeAll(chunk);
        _completeFetches(chunk);
      }
    } finally {
      // Completed chunks may already have been retried by another caller.
      _completeFetches(remaining);
    }
    if (waiting.isNotEmpty) await Future.wait(waiting);
    return written;
  }

  void _completeFetches(Iterable<int> ids) {
    for (final id in ids) {
      if (!_inFlight.remove(id)) continue;
      _fetchCompleters.remove(id)?.complete();
    }
  }

  Future<int> _fetchChunk(List<int> chunk, {int attempt = 0}) async {
    await _throttle();

    final aliases = StringBuffer();
    for (var i = 0; i < chunk.length; i++) {
      aliases.write(' a$i: Media(id: ${chunk[i]}) {');
      aliases.write(' id airingSchedule(perPage: 50) {');
      aliases.write(' nodes { episode airingAt } } }');
    }
    final query = 'query {${aliases.toString()} }';

    try {
      final response = await DioFactory.pluginDio.post<dynamic>(
        _endpoint,
        data: {'query': query},
        options: Options(
          contentType: 'application/json',
          receiveTimeout: const Duration(seconds: 25),
        ),
      );
      final data = response.data;
      if (data is! Map) return 0;
      final payload = data['data'];
      if (payload is! Map) return 0;

      var written = 0;
      for (final entry in payload.entries) {
        final media = entry.value;
        if (media is! Map) continue;
        final mediaId = media['id'];
        final schedule = media['airingSchedule'];
        if (mediaId is! int || schedule is! Map) continue;
        final nodes = schedule['nodes'];
        if (nodes is! List) continue;

        final slots = <AiringSlot>[];
        for (final node in nodes) {
          if (node is! Map) continue;
          final episode = node['episode'];
          final airingAt = node['airingAt'];
          if (episode is! int || airingAt is! int) continue;
          slots.add(
            AiringSlot(
              episode: episode,
              airTime: airingTimeFromEpoch(airingAt),
            ),
          );
        }
        if (slots.isEmpty) continue;
        slots.sort((a, b) => a.episode.compareTo(b.episode));
        _schedules[mediaId] = SeasonSchedule(anilistId: mediaId, slots: slots);
        written++;
      }
      if (written > 0) {
        revision.value++;
        unawaited(_persist());
      }
      return written;
    } catch (error, stackTrace) {
      if (_isRetryable(error) && attempt < _maxRetry) {
        final delay = Duration(milliseconds: 1500 * (1 << attempt));
        KazumiLogger().w(
          'AiringScheduleService: chunk failed, retry ${attempt + 1}/$_maxRetry '
          'in ${delay.inMilliseconds}ms',
          error: error,
        );
        await Future.delayed(delay);
        _lastRequest = DateTime.fromMillisecondsSinceEpoch(0);
        return _fetchChunk(chunk, attempt: attempt + 1);
      }
      KazumiLogger().w(
        'AiringScheduleService: fetch failed',
        error: error,
        stackTrace: stackTrace,
      );
      return 0;
    }
  }

  /// Only rate limiting, 5xx and connection errors are worth retrying.
  bool _isRetryable(Object error) {
    if (error is! DioException) return false;
    final status = error.response?.statusCode;
    if (status == 429) return true;
    if (status != null && status >= 500) return true;
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.connectionError => true,
      _ => false,
    };
  }

  /// Must call isUtc before toLocal, otherwise it is off by one time zone.
  static DateTime airingTimeFromEpoch(int epochSeconds) {
    return DateTime.fromMillisecondsSinceEpoch(
      epochSeconds * 1000,
      isUtc: true,
    ).toLocal();
  }

  Future<void> _throttle() async {
    final wait = _minInterval - DateTime.now().difference(_lastRequest);
    if (wait > Duration.zero) await Future.delayed(wait);
    _lastRequest = DateTime.now();
  }

  /// Does not filter by weekday: Bangumi's air_weekday often disagrees with
  /// AniList.
  Future<Map<int, AiringSlot>> resolveLatest(List<int> bgmIds) async {
    if (bgmIds.isEmpty) return const {};

    await ensureCacheLoaded();
    var mapping = await BgmAniListMap.ensureLoaded();
    if (mapping.isEmpty) {
      await BgmAniListMap.refreshInBackground().timeout(
        const Duration(seconds: 8),
        onTimeout: () {},
      );
      mapping = await BgmAniListMap.ensureLoaded();
    }

    final idMap = <int, int>{};
    for (final bgmId in bgmIds) {
      final anilistId = BgmAniListMap.lookup(bgmId);
      if (anilistId != null) idMap[bgmId] = anilistId;
    }

    await fetch(idMap.values.toList());

    final now = DateTime.now();
    final result = <int, AiringSlot>{};
    idMap.forEach((bgmId, anilistId) {
      final schedule = _schedules[anilistId];
      if (schedule == null || schedule.isEmpty) return;
      final latest = schedule.nextUpcoming(now) ?? schedule.latestAired(now);
      if (latest == null) return;
      final typical = schedule.typicalAirTime(now);
      result[bgmId] = AiringSlot(
        episode: latest.episode,
        airTime: DateTime(
          latest.airTime.year,
          latest.airTime.month,
          latest.airTime.day,
          typical.hour,
          typical.minute,
        ),
      );
    });
    return result;
  }

  /// Queries cached data only without sending requests; awaits the local ID
  /// mapping cache asynchronously for first-screen use.
  Future<Map<int, AiringSlot>> resolveCachedLatestAsync(
    List<int> bgmIds,
  ) async {
    if (bgmIds.isEmpty) return const {};
    await ensureCacheLoaded();
    await BgmAniListMap.ensureLoaded();
    return resolveCachedLatest(bgmIds);
  }

  /// Queries the loaded schedule cache only without sending requests; the
  /// synchronous call only fits when the mapping is already ready.
  Map<int, AiringSlot> resolveCachedLatest(List<int> bgmIds) {
    if (bgmIds.isEmpty) return const {};
    final now = DateTime.now();
    final result = <int, AiringSlot>{};
    for (final bgmId in bgmIds) {
      final anilistId = BgmAniListMap.lookup(bgmId);
      if (anilistId == null) continue;
      final schedule = _schedules[anilistId];
      if (schedule == null || schedule.isEmpty) continue;
      final latest = schedule.nextUpcoming(now) ?? schedule.latestAired(now);
      if (latest == null) continue;
      final typical = schedule.typicalAirTime(now);
      result[bgmId] = AiringSlot(
        episode: latest.episode,
        airTime: DateTime(
          latest.airTime.year,
          latest.airTime.month,
          latest.airTime.day,
          typical.hour,
          typical.minute,
        ),
      );
    }
    return result;
  }

  /// Repeated calls return the same Future.
  Future<void> warmUpOnStartup() {
    return _warmUpFuture ??= _doWarmUp().whenComplete(() {
      _warmUpFuture = null;
    });
  }

  Future<void> _doWarmUp() async {
    try {
      await ensureCacheLoaded();
      final calendar = await BangumiApi.getCalendar();
      final bgmIds = <int>[
        for (final day in calendar)
          for (final item in day) item.id,
      ];
      if (bgmIds.isEmpty) return;
      await resolveLatest(bgmIds);
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'AiringScheduleService: warm up failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
