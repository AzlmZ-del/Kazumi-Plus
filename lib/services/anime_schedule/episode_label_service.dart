import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show VoidCallback, mapEquals, visibleForTesting;
import 'package:kazumi/modules/bangumi/episode_item.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/bangumi_acceleration.dart';
import 'package:path_provider/path_provider.dart';

/// Per-episode label, e.g. "Episode 7 - Enter the Dark Colosseum".
///
/// Episode numbers and titles both come from Bangumi's episode API, an
/// independent source from the airing time (bangumi-data); the dates are not
/// necessarily the same day, so callers must use [labelFor] for
/// multi-time-zone fallback matching.
///
/// Persistence: episode labels rarely change, and a cold start must show them
/// immediately; otherwise the whole column first shows the "Episode N"
/// fallback and then gets replaced one by one with "Episode N - title", which
/// reads as severe lag.
class EpisodeLabelService {
  EpisodeLabelService._(
    this._now,
    this._fetchEpisodes,
    this._source, [
    this._resolveCacheFile,
  ]);

  @visibleForTesting
  EpisodeLabelService.inMemory({
    required DateTime Function() now,
    required Future<List<EpisodeInfo>> Function(int) fetchEpisodes,
    String Function()? source,
    Future<File> Function()? resolveCacheFile,
  }) : this._(
         now,
         (id, _) => fetchEpisodes(id),
         source ?? (() => 'test'),
         resolveCacheFile,
       );

  static final EpisodeLabelService instance = EpisodeLabelService._(
    DateTime.now,
    (id, source) => BangumiApi.getBangumiEpisodesByID(
      id,
      throwOnError: true,
      acceleration: BangumiAcceleration.values.byName(source),
    ),
    () => BangumiAcceleration.current.name,
    _cacheFile,
  );

  final DateTime Function() _now;
  final Future<List<EpisodeInfo>> Function(int, String) _fetchEpisodes;
  final String Function() _source;
  final Future<File> Function()? _resolveCacheFile;

  /// At most 4 in-flight requests at a time. Previously 2 serial ones; 11
  /// shows a day waited over 5 seconds.
  static const int _maxConcurrent = 4;

  final Map<int, _LabelCache> _cache = {};
  final Map<int, Future<Map<String, String>?>> _inFlight = {};

  /// Concurrency gate: first-come-first-served wait queue, replacing the
  /// previous busy wait that polled every 120 ms.
  final List<Completer<void>> _queue = [];
  int _running = 0;

  Future<void>? _loading;
  Future<void>? _saving;
  bool _dirty = false;
  String? _cacheSource;
  int _generation = 0;

  String _syncSource() {
    final source = _source();
    if (_cacheSource != source) {
      _cacheSource = source;
      _generation++;
      _cache.clear();
      _inFlight.clear();
      _loading = null;
      _dirty = false;
    }
    return source;
  }

  bool _isCurrent(String source, int generation) =>
      _syncSource() == source && _generation == generation;

  /// Reads the local cache only, with no network; [cachedLabels] only has
  /// content after the first call returns.
  Future<void> ensureLoaded() {
    final source = _syncSource();
    final existing = _loading;
    if (existing != null) return existing;
    late final Future<void> tracked;
    tracked = _loadFromDisk(source, _generation).whenComplete(() {
      if (identical(_loading, tracked)) _loading = null;
    });
    return _loading = tracked;
  }

  /// Labels of cached entries, for the page to render the first frame
  /// directly.
  Map<int, Map<String, String>?> cachedLabels(Iterable<int> ids) {
    _syncSource();
    final result = <int, Map<String, String>?>{};
    for (final id in ids) {
      final entry = _cache[id];
      if (entry != null) result[id] = entry.labels;
    }
    return result;
  }

  bool _isFresh(DateTime fetchedAt) {
    final now = _now().toLocal();
    final local = fetchedAt.toLocal();
    return !fetchedAt.isAfter(now) &&
        local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
  }

  Set<int> episodeIndexesToRefresh(Iterable<int> ids) {
    _syncSource();
    return {
      for (final id in ids)
        if (_cache[id] == null ||
            _cache[id]!.episodes == null ||
            !_isFresh(_cache[id]!.at))
          id,
    };
  }

  String? fallbackLabelFor(int bgmId, {num? episode, DateTime? now}) {
    _syncSource();
    final episodes = _cache[bgmId]?.episodes;
    if (episodes == null) return null;
    if (episode != null) {
      for (final entry in episodes) {
        if (entry.number == episode) return entry.label;
      }
      return null;
    }
    final instant = now ?? _now();
    final today = DateTime(instant.year, instant.month, instant.day);
    _EpisodeLabel? latest;
    for (final entry in episodes) {
      final date = entry.airDate;
      if (date == null || date.isAfter(today)) continue;
      if (latest == null ||
          date.isAfter(latest.airDate!) ||
          (date == latest.airDate && entry.number > latest.number)) {
        latest = entry;
      }
    }
    return latest?.label;
  }

  Future<void> _loadFromDisk(String source, int generation) async {
    final resolveFile = _resolveCacheFile;
    if (resolveFile == null) return;
    try {
      final file = await resolveFile();
      if (!await file.exists()) return;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (!_isCurrent(source, generation) ||
          decoded is! Map ||
          decoded['source'] != source ||
          decoded['entries'] is! Map) {
        return;
      }
      final now = _now();
      (decoded['entries'] as Map).forEach((key, value) {
        final id = int.tryParse('$key');
        if (id == null || value is! Map) return;
        final at = value['at'];
        final labels = value['labels'];
        if (at is! int || labels is! Map) return;
        final fetchedAt = DateTime.fromMillisecondsSinceEpoch(at);
        if (fetchedAt.isAfter(now)) return;
        final current = _cache[id];
        if (current != null && !fetchedAt.isAfter(current.at)) return;
        final rawEpisodes = value['episodes'];
        final episodes = rawEpisodes is List
            ? rawEpisodes
                  .map(_EpisodeLabel.fromJson)
                  .whereType<_EpisodeLabel>()
                  .toList()
            : null;
        _cache[id] = _LabelCache(fetchedAt, {
          for (final entry in labels.entries)
            if (entry.value is String) '${entry.key}': entry.value as String,
        }, episodes);
      });
      if (_cache.isNotEmpty) {
        KazumiLogger().i('EpisodeLabelService: 从磁盘恢复 ${_cache.length} 条章节文案');
      }
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'EpisodeLabelService: 读取磁盘缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @visibleForTesting
  void debugLoadLegacyCache(
    int bgmId,
    DateTime fetchedAt,
    Map<String, String> labels,
  ) {
    _syncSource();
    _cache[bgmId] = _LabelCache(fetchedAt, Map.unmodifiable(labels));
  }

  @visibleForTesting
  Future<void> flushForTesting() async {
    await _saving;
  }

  /// Load date labels; return null on failure rather than caching a failed result.
  Future<Map<String, String>?> load(int bgmId) => _load(bgmId);

  Future<Map<String, String>?> loadWithEpisodeIndex(int bgmId) =>
      _load(bgmId, requireEpisodeIndex: true);

  Future<Map<String, String>?> _load(
    int bgmId, {
    bool requireEpisodeIndex = false,
  }) {
    final source = _syncSource();
    final cached = _cache[bgmId];
    if (cached != null &&
        (!requireEpisodeIndex || cached.episodes != null) &&
        _isFresh(cached.at)) {
      return Future.value(cached.labels);
    }
    final existing = _inFlight[bgmId];
    if (existing != null) return existing;
    late final Future<Map<String, String>?> tracked;
    tracked = _fetch(bgmId, source, _generation).whenComplete(() {
      if (identical(_inFlight[bgmId], tracked)) _inFlight.remove(bgmId);
    });
    _inFlight[bgmId] = tracked;
    return tracked;
  }

  Future<Map<String, String>?> _fetch(
    int bgmId,
    String source,
    int generation,
  ) async {
    await _acquire();
    try {
      if (!_isCurrent(source, generation)) return null;
      final episodes = await _fetchEpisodes(bgmId, source);
      if (!_isCurrent(source, generation)) return null;
      final labels = <String, StringBuffer>{};
      final indexed = <_EpisodeLabel>[];
      for (final episode in episodes) {
        final number = episode.episode;
        final date = episode.parsedAirDate();
        final rawDate = episode.airDate.trim();
        final parts = <String>[];
        if (number > 0) {
          parts.add('第 $number 话');
        }
        final title = episode.displayTitle();
        // Episode titles are often placeholders themselves (e.g. `EP06` or a
        // localized "Episode 06"), which duplicate the episode number once
        // concatenated.
        if (title.isNotEmpty && !_isPlaceholder(title, number)) {
          parts.add(title);
        }
        final label = parts.join(' · ');
        if (episode.type == 0 && number.isFinite && number > 0) {
          indexed.add(_EpisodeLabel(number, date, label));
        }
        if (rawDate.isEmpty || label.isEmpty) continue;
        final buffer = labels.putIfAbsent(rawDate, StringBuffer.new);
        if (buffer.isNotEmpty) buffer.write('\n');
        buffer.write(label);
      }
      final result = {
        for (final entry in labels.entries) entry.key: entry.value.toString(),
      };
      _cache[bgmId] = _LabelCache(_now(), result, List.unmodifiable(indexed));
      if (_resolveCacheFile != null) {
        _dirty = true;
        unawaited(_persist());
      }
      return result;
    } catch (error) {
      if (_resolveCacheFile != null) {
        KazumiLogger().w(
          'EpisodeLabelService: 拉取章节失败 bgmId=$bgmId',
          error: error,
        );
      }
      return null;
    } finally {
      _release();
    }
  }

  /// Many upstream episodes have no proper title, only placeholders such as
  /// localized "Episode 06" labels, `EP06` or `08`.
  ///
  /// The screenshot showed an "Episode 8 - 08" label: the bare-number title was
  /// not filtered out and duplicated the episode number.
  static bool _isPlaceholder(String title, num number) {
    final compact = title.replaceAll(RegExp(r'\s'), '');
    final digits = number == number.round() ? '${number.toInt()}' : '$number';
    final padded = digits.padLeft(2, '0');
    final lower = compact.toLowerCase();
    return compact == '第$digits話' ||
        compact == '第$digits话' ||
        compact == '第$digits集' ||
        lower == 'ep$digits' ||
        lower == 'ep.$digits' ||
        // Bare-number titles: `8` / `08` / `008` all count as duplicates of
        // the episode number.
        (RegExp(r'^\d+$').hasMatch(compact) &&
            (int.tryParse(compact) == number ||
                compact == padded ||
                int.tryParse(compact) == int.tryParse(digits)));
  }

  Future<void> _acquire() {
    if (_running < _maxConcurrent) {
      _running++;
      return Future.value();
    }
    final completer = Completer<void>();
    _queue.add(completer);
    return completer.future;
  }

  void _release() {
    if (_queue.isNotEmpty) {
      // Hand the slot directly to the next waiter instead of decrementing the
      // count.
      _queue.removeAt(0).complete();
      return;
    }
    _running--;
  }

  /// Serializes persistence to avoid concurrent writes corrupting the file.
  Future<void> _persist() {
    final existing = _saving;
    if (existing != null) return _saving = existing.then((_) => _write());
    return _saving = _write();
  }

  Future<void> _write() async {
    final source = _syncSource();
    final generation = _generation;
    if (!_dirty) return;
    _dirty = false;
    try {
      final payload = {
        'source': source,
        'entries': {
          for (final entry in _cache.entries)
            '${entry.key}': {
              'at': entry.value.at.millisecondsSinceEpoch,
              'labels': entry.value.labels,
              if (entry.value.episodes case final episodes?)
                'episodes': [for (final episode in episodes) episode.toJson()],
            },
        },
      };
      final file = await _resolveCacheFile!();
      if (!_isCurrent(source, generation)) return;
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(jsonEncode(payload), flush: true);
      if (!_isCurrent(source, generation)) {
        await temp.delete();
        return;
      }
      await temp.rename(file.path);
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'EpisodeLabelService: 写入磁盘缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  static Future<File> _cacheFile() async {
    final dir = await getApplicationSupportDirectory();
    final target = Directory('${dir.path}/anime_schedule');
    if (!target.existsSync()) {
      await target.create(recursive: true);
    }
    return File('${target.path}/episode_labels.json');
  }

  /// Finds the episode label of the day from the airing time.
  ///
  /// Upstream airdates do not follow a consistent time zone convention
  /// (measured: mostly UTC days, a few JST), so this probes "UTC -> +9 -> +8"
  /// in order and uses the first hit.
  static String? labelFor(Map<String, String>? labels, DateTime? airTime) {
    if (labels == null || labels.isEmpty || airTime == null) return null;
    final utc = airTime.toUtc();
    for (final offset in const [0, 9, 8]) {
      final shifted = utc.add(Duration(hours: offset));
      final key = _dateKey(shifted);
      final label = labels[key];
      if (label != null && label.isNotEmpty) return label;
    }
    return null;
  }

  static String? resolveLabel(
    Map<String, String>? labels,
    DateTime? airTime,
    String? fallback,
  ) => labelFor(labels, airTime) ?? fallback;

  static String _dateKey(DateTime value) {
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return '${value.year}-$month-$day';
  }
}

class _LabelCache {
  const _LabelCache(this.at, this.labels, [this.episodes]);

  final DateTime at;
  final Map<String, String> labels;
  // Null identifies legacy caches that cannot resolve an episode number.
  final List<_EpisodeLabel>? episodes;
}

class _EpisodeLabel {
  const _EpisodeLabel(this.number, this.airDate, this.label);

  final num number;
  final DateTime? airDate;
  final String label;

  Map<String, dynamic> toJson() => {
    'number': number,
    'airDate': airDate == null ? '' : EpisodeLabelService._dateKey(airDate!),
    'label': label,
  };

  static _EpisodeLabel? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final number = raw['number'];
    final label = raw['label'];
    final airDate = raw['airDate'];
    if (number is! num ||
        !number.isFinite ||
        number <= 0 ||
        label is! String ||
        label.isEmpty ||
        airDate is! String) {
      return null;
    }
    final parsed = EpisodeInfo(
      id: 0,
      episode: number,
      type: 0,
      name: '',
      nameCn: '',
      airDate: airDate,
    ).parsedAirDate();
    return _EpisodeLabel(number, parsed, label);
  }
}

/// Per-episode label state for the schedule page.
///
/// Extracted from the page so it can be unit tested: the previous "after
/// loading, only setState was called and writing back the return value was
/// forgotten" bug shipped all the way to a real device because this
/// page-level logic was completely uncovered.
class EpisodeLabelsStore {
  EpisodeLabelsStore({
    Future<Map<String, String>?> Function(int bgmId)? loader,
    VoidCallback? onChanged,
  }) : _loader = loader ?? EpisodeLabelService.instance.load,
       _onChanged = onChanged;

  final Future<Map<String, String>?> Function(int bgmId) _loader;

  /// Called after any write; the page uses it to trigger a rebuild.
  final VoidCallback? _onChanged;

  Map<int, Map<String, String>?> _labels = const {};
  final Map<int, Future<void>> _inFlight = {};

  Map<int, Map<String, String>?> get labels => _labels;

  /// Merges persisted labels in directly without sending requests.
  void merge(Map<int, Map<String, String>?> cached) {
    final changed = {
      for (final entry in cached.entries)
        if (!mapEquals(_labels[entry.key], entry.value)) entry.key: entry.value,
    };
    if (changed.isEmpty) return;
    _labels = {..._labels, ...changed};
    _onChanged?.call();
  }

  /// Keeps already shown labels; on re-check the loader decides whether to go
  /// online.
  Future<void> loadAll(Iterable<int> ids) =>
      _load(ids.toSet().map(_loadOrJoin));

  /// Loads missing labels; existing disk or in-memory labels do not trigger a
  /// network re-check.
  Future<void> loadMissing(Iterable<int> ids) => _load(
    ids
        .toSet()
        .where((id) => _inFlight.containsKey(id) || !_labels.containsKey(id))
        .map(_loadOrJoin),
  );

  Future<void> _load(Iterable<Future<void>> futures) async {
    await Future.wait(futures);
  }

  Future<void> _loadOrJoin(int id) {
    final existing = _inFlight[id];
    if (existing != null) return existing;

    late final Future<void> tracked;
    tracked = _loadOne(id).whenComplete(() {
      if (identical(_inFlight[id], tracked)) _inFlight.remove(id);
    });
    _inFlight[id] = tracked;
    return tracked;
  }

  Future<void> _loadOne(int id) async {
    final labels = await _loader(id);
    if (labels != null && !mapEquals(_labels[id], labels)) {
      _labels = {..._labels, id: labels};
      _onChanged?.call();
    }
  }
}
