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
  BangumiDataService._();

  static final BangumiDataService instance = BangumiDataService._();

  static const String _dataPath = 'dist/data.json';

  /// Slim window: keep one year back (past seasons stay viewable) and half a
  /// year ahead (the next season already scheduled).
  static const int _keepPastDays = 400;
  static const int _keepFutureDays = 400;

  /// Cache lifetime: bangumi-data is rebuilt by CI once a day, so half a day is
  /// fresh enough.
  static const Duration _cacheTtl = Duration(hours: 12);

  static String get _dataUrlDirect =>
      'https://raw.githubusercontent.com/bangumi-data/bangumi-data/master/'
      '$_dataPath';

  /// Rewrites the data source URL according to the rules acceleration tier.
  ///
  /// [RulesMirror.map] only accepts built-in rule repositories; this uses its
  /// prefix/path-style rewrite capability and falls back to GitHub raw when
  /// unavailable.
  static String get _dataUrl {
    final mirror = RulesMirror.current;
    final mapped = mirror.map(_dataUrlDirect);
    if (mapped != null) return mapped;
    final prefix = mirror.prefixOrNull;
    if (prefix != null) return '$prefix$_dataUrlDirect';
    return _dataUrlDirect;
  }

  BangumiDataSnapshot? _snapshot;
  Future<BangumiDataSnapshot?>? _loading;
  Future<void>? _refreshFuture;

  /// Incremented on every snapshot update; the page rebuilds from it.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  DateTime? get fetchedAt => _snapshot?.fetchedAt;

  BangumiDataSnapshot? get snapshot => _snapshot;

  /// Injects a snapshot directly, for tests and offline verification.
  @visibleForTesting
  void debugLoadSnapshot(BangumiDataSnapshot snapshot) {
    _snapshot = snapshot;
    revision.value++;
  }

  /// Reads the local cache only; returns null without going online when there
  /// is no cache.
  Future<BangumiDataSnapshot?> ensureLoaded() {
    final cached = _snapshot;
    if (cached != null) return Future.value(cached);
    return _loading ??= _loadFromDisk();
  }

  Future<BangumiDataSnapshot?> _loadFromDisk() async {
    try {
      final file = await _cacheFile();
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      final snapshot = BangumiDataSnapshot.decode(raw);
      if (snapshot == null) {
        KazumiLogger().w('BangumiDataService: 缓存格式不兼容，忽略');
        return null;
      }
      _snapshot = snapshot;
      return snapshot;
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'BangumiDataService: 读取缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    } finally {
      _loading = null;
    }
  }

  bool get _stale {
    final at = _snapshot?.fetchedAt;
    if (at == null) return true;
    return DateTime.now().difference(at) > _cacheTtl;
  }

  /// Background refresh: fetch upstream when the cache is stale or on first
  /// launch.
  ///
  /// Reuse an ongoing refresh; await only when no local snapshot is available.
  Future<void> refreshInBackground({bool force = false}) {
    final existing = _refreshFuture;
    if (existing != null) return existing;
    if (!force && !_stale) return Future.value();
    return _refreshFuture = _refresh().whenComplete(() {
      _refreshFuture = null;
    });
  }

  Future<void> _refresh() async {
    try {
      final response = await DioFactory.pluginDio.get<String>(
        _dataUrl,
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 60),
          // Upstream CI rebuilds daily, so a missing 304 does not matter;
          // freshness is judged by time only.
          headers: {HttpHeaders.acceptEncodingHeader: 'gzip'},
        ),
      );
      final raw = response.data;
      if (raw == null || raw.length < 1024) {
        KazumiLogger().w('BangumiDataService: 上游响应异常，保留旧数据');
        return;
      }
      final slim = await compute(_pruneBangumiData, raw);
      if (slim == null || slim.isEmpty) return;
      final snapshot = BangumiDataSnapshot.decode(slim);
      if (snapshot == null) {
        KazumiLogger().w('BangumiDataService: 瘦身结果无法解析');
        return;
      }
      final file = await _cacheFile();
      // Atomic write: a killed process leaves no truncated cache.
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(slim, flush: true);
      await temp.rename(file.path);
      _snapshot = snapshot;
      revision.value++;
      KazumiLogger().i(
        'BangumiDataService: 刷新完成，${snapshot.items.length} 条在放送条目',
      );
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'BangumiDataService: 刷新失败，保留旧数据',
        error: error,
        stackTrace: stackTrace,
      );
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
    final snapshot = fromSnapshot ?? _snapshot;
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

String? _pruneBangumiData(String raw) {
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

    final now = DateTime.now().toUtc();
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
      fetchedAt: DateTime.now(),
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
