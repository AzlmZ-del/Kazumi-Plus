import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:kazumi/modules/bangumi/bangumi_data_snapshot.dart';
import 'package:kazumi/modules/bangumi/site_schedule.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/rules_mirror.dart';
import 'package:path_provider/path_provider.dart';

/// Builds "daily airing time + platform" from bangumi-data.
///
/// The upstream dataset is a full dump (8 MB); it is slimmed here in an isolate
/// into a compact structure covering only entries that aired within the last
/// year, then persisted. Weekly recurrence rules are expanded locally
/// afterwards, with no further network access.
class BangumiDataService {
  BangumiDataService._()
    : _now = DateTime.now,
      _sourceUrl = (() => _dataUrl),
      _resolveCacheFile = _cacheFile,
      _fetch = ((url, options) =>
          DioFactory.pluginDio.get<String>(url, options: options));

  @visibleForTesting
  BangumiDataService.forTesting({
    required DateTime Function() now,
    required String Function() sourceUrl,
    required Future<File> Function() resolveCacheFile,
    required Future<Response<String>> Function(String, Options) fetch,
  }) : _now = now,
       _sourceUrl = sourceUrl,
       _resolveCacheFile = resolveCacheFile,
       _fetch = fetch;

  final DateTime Function() _now;
  final String Function() _sourceUrl;
  final Future<File> Function() _resolveCacheFile;
  final Future<Response<String>> Function(String, Options) _fetch;

  static final BangumiDataService instance = BangumiDataService._();

  static const String _dataPath = 'dist/data.json';

  static const int _keepPastDays = 400;
  static const int _keepFutureDays = 400;

  static String get _dataUrlDirect =>
      'https://raw.githubusercontent.com/bangumi-data/bangumi-data/master/'
      '$_dataPath';

  static String get _dataUrl => dataUrlFor(RulesMirror.current);

  @visibleForTesting
  static String dataUrlFor(RulesMirror mirror) =>
      mirror.mapGithubRaw(_dataUrlDirect) ?? _dataUrlDirect;

  BangumiDataSnapshot? _snapshot;
  String? _rawData;
  DateTime? _prunedAt;
  Map<String, dynamic>? _diskPayload;
  final Map<String, DateTime> _attemptedAt = {};
  String? _activeSource;
  String? _snapshotSource;
  DateTime? _checkedAt;
  String? _etag;
  String? _lastModified;
  int _generation = 0;
  Future<BangumiDataSnapshot?>? _loading;
  Future<void>? _refreshFuture;

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  DateTime? get fetchedAt => snapshot?.fetchedAt;

  bool get isFresh =>
      _snapshotSource == _sourceUrl() &&
      _rawData != null &&
      _isToday(_checkedAt) &&
      _isToday(_prunedAt);

  bool _isToday(DateTime? at) {
    if (at == null) return false;
    final now = _now();
    final local = at.toLocal();
    final today = now.toLocal();
    return !at.isAfter(now) &&
        local.year == today.year &&
        local.month == today.month &&
        local.day == today.day;
  }

  BangumiDataSnapshot? get snapshot {
    _selectSource();
    return _snapshot;
  }

  String _selectSource() {
    final source = _sourceUrl();
    if (_activeSource != source) {
      _activeSource = source;
      _generation++;
      _snapshot = null;
      _rawData = null;
      _prunedAt = null;
      _diskPayload = null;
      _snapshotSource = null;
      _checkedAt = null;
      _etag = null;
      _lastModified = null;
      _loading = null;
      _refreshFuture = null;
    }
    return source;
  }

  bool _isCurrent(String source, int generation) =>
      _activeSource == source &&
      _generation == generation &&
      _sourceUrl() == source;

  @visibleForTesting
  void debugLoadSnapshot(BangumiDataSnapshot snapshot) {
    _snapshotSource = _selectSource();
    _snapshot = snapshot;
    _checkedAt = snapshot.fetchedAt;
    revision.value++;
  }

  Future<BangumiDataSnapshot?> ensureLoaded() {
    final source = _selectSource();
    if (_snapshot != null) return Future.value(_snapshot);
    return _loading ??= _loadFromDisk(source, _generation);
  }

  Future<BangumiDataSnapshot?> _loadFromDisk(
    String source,
    int generation,
  ) async {
    try {
      final file = await _resolveCacheFile();
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      if (!_isCurrent(source, generation)) return null;
      final hasMetadata = decoded.containsKey('cacheVersion');
      if (hasMetadata &&
          decoded['cacheVersion'] != 1 &&
          decoded['cacheVersion'] != 2) {
        return null;
      }
      _diskPayload = hasMetadata
          ? Map<String, dynamic>.from(decoded)
          : {'cacheVersion': 2, 'snapshot': decoded};
      final attempts = decoded['attemptedAt'];
      if (attempts is Map) {
        for (final entry in attempts.entries) {
          if (entry.key is String && entry.value is int) {
            final at = DateTime.fromMillisecondsSinceEpoch(entry.value);
            final existing = _attemptedAt[entry.key];
            if (existing == null || at.isAfter(existing)) {
              _attemptedAt[entry.key as String] = at;
            }
          }
        }
      }
      if (hasMetadata && decoded['source'] != source) return null;
      final loaded = BangumiDataSnapshot.decode(
        hasMetadata ? jsonEncode(decoded['snapshot']) : raw,
      );
      if (loaded == null) return null;
      _snapshot = loaded;
      if (hasMetadata) {
        _snapshotSource = source;
        final checked = decoded['checkedAt'];
        _checkedAt = checked is int
            ? DateTime.fromMillisecondsSinceEpoch(checked)
            : null;
        final pruned = decoded['prunedAt'];
        _prunedAt = pruned is int
            ? DateTime.fromMillisecondsSinceEpoch(pruned)
            : null;
        _rawData = decoded['raw'] is String ? decoded['raw'] as String : null;
        _etag = decoded['etag'] is String ? decoded['etag'] as String : null;
        _lastModified = decoded['lastModified'] is String
            ? decoded['lastModified'] as String
            : null;
      }
      return loaded;
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'BangumiDataService: 读取缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<BangumiDataSnapshot?> prepare({bool force = false}) async {
    final source = _selectSource();
    final generation = _generation;
    await refreshInBackground(force: force);
    return _isCurrent(source, generation) && _snapshotSource == source
        ? _snapshot
        : null;
  }

  Future<void> refreshInBackground({bool force = false}) {
    final source = _selectSource();
    final existing = _refreshFuture;
    if (existing != null) return existing;
    late final Future<void> pending;
    pending = _prepareRefresh(source, _generation, force).whenComplete(() {
      if (identical(_refreshFuture, pending)) _refreshFuture = null;
    });
    return _refreshFuture = pending;
  }

  Future<void> _prepareRefresh(
    String source,
    int generation,
    bool force,
  ) async {
    await ensureLoaded();
    if (!_isCurrent(source, generation)) return;
    if (!force && (isFresh || _isToday(_attemptedAt[source]))) return;
    final attemptedAt = _now();
    _attemptedAt[source] = attemptedAt;
    var updated = _snapshot;
    var prunedAt = _prunedAt;
    if (_snapshotSource == source && _rawData != null && !_isToday(prunedAt)) {
      updated = await _prune(_rawData!, attemptedAt, _snapshot!.fetchedAt);
      if (updated != null) prunedAt = attemptedAt;
    }
    if (!_isCurrent(source, generation)) return;
    final payload = <String, dynamic>{
      ...?_diskPayload,
      'cacheVersion': 2,
      'attemptedAt': {
        for (final entry in _attemptedAt.entries)
          entry.key: entry.value.millisecondsSinceEpoch,
      },
      if (updated != null && _snapshotSource == source) ...{
        'snapshot': jsonDecode(updated.encode()),
        'prunedAt': prunedAt?.millisecondsSinceEpoch,
      },
    };
    if (await _writeCache(source, generation, payload) &&
        _isCurrent(source, generation) &&
        updated != null &&
        !identical(updated, _snapshot)) {
      _snapshot = updated;
      _prunedAt = prunedAt;
      revision.value++;
    }
    if (_isCurrent(source, generation)) await _refresh(source, generation);
  }

  Future<BangumiDataSnapshot?> _prune(
    String raw,
    DateTime prunedAt,
    DateTime fetchedAt,
  ) async {
    final slim = await compute(_pruneBangumiDataAt, (raw, prunedAt));
    final parsed = slim == null ? null : BangumiDataSnapshot.decode(slim);
    return parsed == null
        ? null
        : BangumiDataSnapshot(
            fetchedAt: fetchedAt,
            items: parsed.items,
            sites: parsed.sites,
          );
  }

  Future<void> _refresh(String source, int generation) async {
    try {
      final conditional = _snapshotSource == source && _rawData != null;
      final headers = <String, dynamic>{
        HttpHeaders.acceptEncodingHeader: 'gzip',
        if (conditional && _etag != null && _etag!.isNotEmpty)
          HttpHeaders.ifNoneMatchHeader: _etag!,
        if (conditional && _lastModified != null && _lastModified!.isNotEmpty)
          HttpHeaders.ifModifiedSinceHeader: _lastModified!,
      };
      final response = await _fetch(
        source,
        Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 60),
          validateStatus: (status) => status == 200 || status == 304,
          headers: headers,
        ),
      );
      if (!_isCurrent(source, generation)) return;
      final checkedAt = _now();
      final unchanged = response.statusCode == 304;
      if (unchanged && (!conditional || headers.length == 1)) return;
      if (!unchanged && response.statusCode != 200) return;
      final raw = unchanged ? _rawData : response.data;
      if (raw == null || raw.trim().isEmpty) return;
      final updated = unchanged && _isToday(_prunedAt)
          ? _snapshot
          : await _prune(
              raw,
              checkedAt,
              unchanged ? _snapshot!.fetchedAt : checkedAt,
            );
      if (updated == null || !_isCurrent(source, generation)) return;
      final etag =
          response.headers.value(HttpHeaders.etagHeader) ??
          (response.statusCode == 304 ? _etag : null);
      final lastModified =
          response.headers.value(HttpHeaders.lastModifiedHeader) ??
          (response.statusCode == 304 ? _lastModified : null);
      final written = await _writeCache(source, generation, {
        'cacheVersion': 2,
        'source': source,
        'checkedAt': checkedAt.millisecondsSinceEpoch,
        'prunedAt': checkedAt.millisecondsSinceEpoch,
        'attemptedAt': {
          for (final entry in _attemptedAt.entries)
            entry.key: entry.value.millisecondsSinceEpoch,
        },
        'etag': etag,
        'lastModified': lastModified,
        'raw': raw,
        'snapshot': jsonDecode(updated.encode()),
      });
      if (!written || !_isCurrent(source, generation)) return;
      final changed = !identical(_snapshot, updated);
      _snapshot = updated;
      _snapshotSource = source;
      _checkedAt = checkedAt;
      _prunedAt = checkedAt;
      _rawData = raw;
      _etag = etag;
      _lastModified = lastModified;
      if (changed) revision.value++;
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'BangumiDataService: 刷新失败，保留旧数据',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<bool> _writeCache(
    String source,
    int generation,
    Map<String, dynamic> payload,
  ) async {
    File? temp;
    try {
      final file = await _resolveCacheFile();
      if (!_isCurrent(source, generation)) return false;
      temp = File('${file.path}.$generation.tmp');
      await temp.writeAsString(jsonEncode(payload), flush: true);
      if (!_isCurrent(source, generation)) return false;
      // Keep source validation and atomic replacement in the same event turn.
      temp.renameSync(file.path);
      _diskPayload = payload;
      return true;
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'BangumiDataService: 写入缓存失败，保留旧数据',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    } finally {
      if (temp != null && temp.existsSync()) temp.deleteSync();
    }
  }

  static Future<File> _cacheFile() async {
    final dir = await getApplicationSupportDirectory();
    // writeAsString does not create parent directories; the first write would
    // throw PathNotFoundException.
    final target = Directory('${dir.path}/anime_schedule');
    if (!target.existsSync()) {
      await target.create(recursive: true);
    }
    return File('${target.path}/bangumi_data.json');
  }

  /// Expands the airing events of one week.
  ///
  /// Returns `bgmId -> local date key (YYYY-MM-DD) -> platforms and times of
  /// that day`.
  /// [monday] is 00:00 of that day in the local time zone, covering Monday
  /// through Sunday.
  Map<int, Map<String, SiteSchedule>> buildWeek(
    DateTime monday, {
    BangumiDataSnapshot? fromSnapshot,
  }) {
    final snapshot = fromSnapshot ?? this.snapshot;
    if (snapshot == null) return const {};
    final start = DateTime(monday.year, monday.month, monday.day);
    // Expand one extra day: a platform slot late on Sunday may land in the
    // small hours of Monday.
    final end = DateTime(start.year, start.month, start.day + 8);

    final result = <int, Map<String, SiteSchedule>>{};
    for (final item in snapshot.items) {
      // Finished entries would still expand while their recurrence rule
      // remains; filter them out by range first.
      final finish = item.end;
      if (finish != null && finish.isBefore(start)) continue;
      final first = item.begin;
      if (first != null && first.isAfter(end)) continue;
      final entries = _buildItemWeek(item, snapshot.sites, start, end);
      if (entries == null || entries.isEmpty) continue;
      result[item.bgmId] = entries;
    }
    return result;
  }

  Map<String, SiteSchedule>? _buildItemWeek(
    BangumiDataItem item,
    Map<String, BangumiSiteMeta> siteMeta,
    DateTime start,
    DateTime end,
  ) {
    final broadcast = <DateTime>[
      if (item.broadcastRule != null)
        ...expandRrule(item.broadcastRule!, start, end),
    ];

    // Bucket platform events by local date.
    final platforms = <String, List<_PlatformEvent>>{};
    for (final site in item.sites) {
      final rule = site.rule;
      if (rule == null) continue;
      final meta = siteMeta[site.site];
      if (meta == null || !meta.isOnAir) continue;
      for (final at in expandRrule(rule, start, end)) {
        final local = at.toLocal();
        final key = localDateKey(local);
        final url = meta.urlFor(site.id);
        (platforms[key] ??= []).add(
          _PlatformEvent(
            name: meta.title,
            at: local,
            url: url,
            regions: meta.regions,
          ),
        );
      }
    }
    if (platforms.isEmpty) return null;

    final entries = <String, SiteSchedule>{};
    for (var day = 0; day < 7; day++) {
      final date = DateTime(start.year, start.month, start.day + day);
      final key = localDateKey(date);
      final nextKey = localDateKey(
        DateTime(date.year, date.month, date.day + 1),
      );
      final today = platforms[key] ?? const <_PlatformEvent>[];

      // Airing-day anchor: the occurrence of the item-level rule that falls on
      // this local date.
      DateTime? anchor;
      for (final at in broadcast) {
        final local = at.toLocal();
        if (localDateKey(local) == key) {
          anchor = local;
          break;
        }
      }

      // "Next day" suffix: the platform time falls on the day after the airing
      // day and within 24 hours.
      final following = <_PlatformEvent>[];
      if (anchor != null) {
        for (final event in platforms[nextKey] ?? const <_PlatformEvent>[]) {
          if (event.at.difference(anchor).inHours <= 24) {
            following.add(event);
          }
        }
      }

      if (today.isEmpty && following.isEmpty) continue;

      final ordered = [...today, ...following]
        ..sort((a, b) => a.at.compareTo(b.at));
      entries[key] = SiteSchedule(
        airTime: anchor ?? (today.isNotEmpty ? today.first.at : null),
        platforms: [
          for (final event in ordered)
            SchedulePlatform(
              name: event.name,
              time:
                  '${following.contains(event) ? '次日 ' : ''}'
                  '${_formatHm(event.at)}',
              url: event.url,
              regions: event.regions,
            ),
        ],
      );
    }
    return entries.isEmpty ? null : entries;
  }

  static String _formatHm(DateTime time) {
    final hour = time.hour.toString().padLeft(2, '0');
    final minute = time.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }
}

class _PlatformEvent {
  const _PlatformEvent({
    required this.name,
    required this.at,
    required this.url,
    required this.regions,
  });

  final String name;
  final DateTime at;
  final String? url;
  final List<String> regions;
}

/// Expands ISO 8601 recurrence rules; only `R/<time>/P<n>D`, as it actually
/// appears in bangumi-data, is supported.
///
/// Anything outside that scope returns an empty list: better to show fewer
/// schedule entries than to guess a wrong time.
List<DateTime> expandRrule(String rule, DateTime from, DateTime to) {
  if (!rule.startsWith('R/')) return const [];
  final parts = rule.split('/');
  if (parts.length != 3) return const [];
  final anchor = DateTime.tryParse(parts[1])?.toUtc();
  if (anchor == null) return const [];
  final period = parts[2];
  if (!period.startsWith('P') || !period.endsWith('D')) return const [];
  final days = int.tryParse(period.substring(1, period.length - 1));
  if (days == null || days <= 0) return const [];
  final step = Duration(days: days);
  final startUtc = from.toUtc();
  final endUtc = to.toUtc();
  if (anchor.isAfter(endUtc)) return const [];

  var cursor = anchor;
  if (cursor.isBefore(startUtc)) {
    final skipped = startUtc.difference(cursor).inMicroseconds;
    final stepMicros = step.inMicroseconds;
    final periods = skipped ~/ stepMicros + (skipped % stepMicros == 0 ? 0 : 1);
    cursor = cursor.add(step * periods);
  }
  final result = <DateTime>[];
  // Upper bound as a fallback: a normal week has at most 8 occurrences; keeps
  // abnormal rules from looping forever.
  while (!cursor.isAfter(endUtc) && result.length < 32) {
    result.add(cursor);
    cursor = cursor.add(step);
  }
  return result;
}

/// Slims the full data.json down to a schedule snapshot in an isolate.
@visibleForTesting
String? pruneBangumiData(String raw) => _pruneBangumiData(raw);

String? _pruneBangumiData(String raw) =>
    _pruneBangumiDataAt((raw, DateTime.now()));

String? _pruneBangumiDataAt((String, DateTime) input) {
  final (raw, fetchedAt) = input;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final rawSites = decoded['siteMeta'];
    final rawItems = decoded['items'];
    if (rawSites is! Map || rawItems is! List) return null;

    final sites = <String, BangumiSiteMeta>{};
    rawSites.forEach((key, value) {
      if (key is! String || value is! Map) return;
      final title = value['title'];
      if (title is! String) return;
      final rawRegions = value['regions'];
      sites[key] = BangumiSiteMeta(
        key: key,
        title: title,
        type: (value['type'] as String?) ?? '',
        urlTemplate: value['urlTemplate'] as String?,
        regions: [
          if (rawRegions is List)
            for (final region in rawRegions)
              if (region is String) region,
        ],
      );
    });

    final now = fetchedAt.toUtc();
    final keepFrom = now.subtract(
      const Duration(days: BangumiDataService._keepPastDays),
    );
    final keepTo = now.add(
      const Duration(days: BangumiDataService._keepFutureDays),
    );

    final items = <BangumiDataItem>[];
    for (final entry in rawItems) {
      if (entry is! Map) continue;
      final parsed = _pruneItem(entry, sites, keepFrom, keepTo);
      if (parsed != null) items.add(parsed);
    }
    if (items.isEmpty) return null;
    return BangumiDataSnapshot(
      fetchedAt: fetchedAt,
      items: items,
      sites: sites,
    ).encode();
  } catch (_) {
    return null;
  }
}

BangumiDataItem? _pruneItem(
  Map<Object?, Object?> raw,
  Map<String, BangumiSiteMeta> sites,
  DateTime keepFrom,
  DateTime keepTo,
) {
  final rawSites = raw['sites'];
  if (rawSites is! List) return null;

  int? bgmId;
  final kept = <BangumiSiteEntry>[];
  for (final site in rawSites) {
    if (site is! Map) continue;
    final key = site['site'];
    final id = site['id'];
    if (key is! String || id is! String) continue;
    if (key == 'bangumi') bgmId = int.tryParse(id);
    final meta = sites[key];
    // Only keep airing platforms: info sites and resource sites never make it
    // into the schedule.
    if (meta == null || !meta.isOnAir) continue;
    final rule = site['broadcast'];
    kept.add(
      BangumiSiteEntry(
        site: key,
        id: id,
        rule: rule is String && rule.isNotEmpty ? rule : null,
      ),
    );
  }
  if (bgmId == null || kept.isEmpty) return null;

  final begin = parseUtcIso(raw['begin']);
  final end = parseUtcIso(raw['end']);
  // An entry without a first air date cannot be judged against the airing
  // window; treat it as out of range.
  if (begin == null && end == null) return null;
  if (end != null && end.isBefore(keepFrom)) return null;
  if (begin != null && begin.isAfter(keepTo)) return null;

  final translate = raw['titleTranslate'];
  var zh = '';
  if (translate is Map) {
    for (final locale in const ['zh-Hans', 'zh-Hant']) {
      final value = translate[locale];
      if (value is List && value.isNotEmpty && value.first is String) {
        zh = value.first as String;
        break;
      }
    }
  }

  return BangumiDataItem(
    bgmId: bgmId,
    title: (raw['title'] as String?) ?? '',
    titleZh: zh,
    begin: begin,
    end: end,
    broadcastRule: raw['broadcast'] is String
        ? raw['broadcast'] as String
        : null,
    sites: kept,
  );
}
