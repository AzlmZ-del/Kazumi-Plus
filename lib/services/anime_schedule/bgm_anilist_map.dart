import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show compute;
import 'package:dio/dio.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/rules_mirror.dart';
import 'package:path_provider/path_provider.dart';

/// Offline mapping from Bangumi subject ID to AniList anime ID.
///
/// Taken from BangumiExtLinker's anime_map.csv, slimmed to two columns and
/// cached in the app's private directory.
class BgmAniListMap {
  BgmAniListMap._();

  /// Used by the direct-connection tier: measured to connect better than
  /// raw.githubusercontent.com without a proxy.
  static const String _csvUrlPages =
      'https://rhilip.github.io/BangumiExtLinker/data/anime_map.csv';

  /// Used by the mirror tier: prefix mirrors only accept GitHub domains;
  /// appending github.io returns 404.
  static const String _csvUrlRaw =
      'https://raw.githubusercontent.com/rhilip/BangumiExtLinker/'
      'master/data/anime_map.csv';

  /// Prefix mirrors append GitHub raw directly; all other tiers (including
  /// gitcode) fall back to Pages.
  ///
  /// Do not list the enum members one by one: mirror tiers keep being added,
  /// and an exhaustive switch would need editing here for every new tier.
  static String get _csvUrl {
    final prefix = RulesMirror.current.prefixOrNull;
    return prefix == null ? _csvUrlPages : '$prefix$_csvUrlRaw';
  }

  static Map<String, int>? _cache;
  static Future<Map<String, int>>? _loading;
  static DateTime? _lastFetch;
  static String? _etag;

  /// Tier used by the last fetch; switching tiers requires a refetch.
  static String? _lastFetchedSource;

  static Future<void>? _refreshFuture;

  /// Reads the local cache only, with no network access; refreshing is left to
  /// [refreshInBackground].
  static Future<Map<String, int>> ensureLoaded() {
    final cached = _cache;
    if (cached != null) return Future.value(cached);
    return _loading ??= _load();
  }

  /// Whether the last fetch predates midnight (not refreshed today yet).
  static bool _stale() {
    final last = _lastFetch;
    if (last == null) return true;
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    return last.isBefore(todayStart);
  }

  static Future<Map<String, int>> _load() async {
    final cacheFile = await _cacheFile();
    try {
      if (await cacheFile.exists()) {
        final raw = await cacheFile.readAsString();
        final sep = raw.indexOf('\n');
        if (sep > 0) {
          _etag = raw.substring(0, sep);
          _cache = _parse(raw.substring(sep + 1));
        } else {
          _cache = _parse(raw);
        }
        _lastFetch = (await cacheFile.stat()).modified;
        _lastFetchedSource = await _readSourceMarker(cacheFile);
      }
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'BgmAniListMap: read cache failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
    _loading = null;
    return _cache ?? const {};
  }

  /// Return a shared refresh future so missing mappings can await startup refresh.
  static Future<void> refreshInBackground() {
    final existing = _refreshFuture;
    if (existing != null) return existing;
    final sourceChanged =
        _lastFetchedSource != null &&
        _lastFetchedSource != RulesMirror.current.name;
    if (!_stale() && !sourceChanged) return Future.value();
    return _refreshFuture = _refresh().whenComplete(() {
      _refreshFuture = null;
    });
  }

  static Future<void> _refresh() async {
    try {
      var response = await _fetchCsv();
      // A 304 paired with an empty cache would be stuck forever; drop the ETag
      // and force a refetch.
      if (response.statusCode == 304 && (_cache == null || _cache!.isEmpty)) {
        KazumiLogger().w(
          'BgmAniListMap: 304 but cache is empty, refetching without etag',
        );
        _etag = null;
        response = await _fetchCsv();
      }
      if (response.statusCode == 304) {
        _lastFetch = DateTime.now();
        _lastFetchedSource = RulesMirror.current.name;
        await _writeSourceMarker(await _cacheFile());
        KazumiLogger().i('BgmAniListMap: not modified (etag match)');
        return;
      }
      final raw = response.data is String
          ? response.data as String
          : (response.data ?? '').toString();
      final slim = await compute(_slimCsv, raw);
      final newEtag = response.headers.value(HttpHeaders.etagHeader);
      final cacheFile = await _cacheFile();
      // Atomic write so a killed process cannot leave a truncated JSON file.
      final temp = File('${cacheFile.path}.tmp');
      await temp.writeAsString('${newEtag ?? ''}\n$slim', flush: true);
      await temp.rename(cacheFile.path);
      _cache = _parse(slim);
      _etag = newEtag;
      _lastFetch = DateTime.now();
      _lastFetchedSource = RulesMirror.current.name;
      await _writeSourceMarker(cacheFile);
      KazumiLogger().i(
        'BgmAniListMap: background refresh ok, ${_cache!.length} entries',
      );
    } catch (error, stackTrace) {
      KazumiLogger().w(
        'BgmAniListMap: background refresh failed, ignored',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  static Future<String?> _readSourceMarker(File cacheFile) async {
    try {
      final marker = File('${cacheFile.path}.source');
      if (!await marker.exists()) return null;
      final text = (await marker.readAsString()).trim();
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writeSourceMarker(File cacheFile) async {
    try {
      await File(
        '${cacheFile.path}.source',
      ).writeAsString(RulesMirror.current.name, flush: true);
    } catch (_) {}
  }

  /// Conditional request with If-None-Match; returns an empty 304 body when the
  /// content is unchanged.
  static Future<Response<String>> _fetchCsv() async {
    return DioFactory.pluginDio.get<String>(
      _csvUrl,
      options: Options(
        responseType: ResponseType.plain,
        receiveTimeout: const Duration(seconds: 60),
        validateStatus: (status) => status != null && status < 400,
        headers: {
          if (_etag != null && _etag!.isNotEmpty)
            HttpHeaders.ifNoneMatchHeader: _etag!,
        },
      ),
    );
  }

  static Future<File> _cacheFile() async {
    final dir = await getApplicationSupportDirectory();
    // writeAsString does not create parent directories; the first write would
    // throw PathNotFoundException.
    final target = Directory('${dir.path}/anime_schedule');
    if (!target.existsSync()) {
      await target.create(recursive: true);
    }
    return File('${target.path}/bgm_anilist_map.json');
  }

  static Map<String, int> _parse(String raw) {
    final decoded = jsonDecode(raw);
    final result = <String, int>{};
    if (decoded is Map) {
      decoded.forEach((key, value) {
        if (value is int) result['$key'] = value;
      });
    }
    return result;
  }

  /// Runs in an isolate; commas inside quotes are handled by the state machine.
  static String _slimCsv(String csv) {
    final result = <String, int>{};
    final rows = _splitCsvRows(csv);
    if (rows.isEmpty) return jsonEncode(result);
    final head = rows.first;
    final bgmCol = head.indexOf('bgm_id');
    final anilistCol = head.indexOf('anilist_id');
    if (bgmCol < 0 || anilistCol < 0) return jsonEncode(result);

    for (var i = 1; i < rows.length; i++) {
      final cols = rows[i];
      if (anilistCol >= cols.length || bgmCol >= cols.length) continue;
      final bgm = cols[bgmCol];
      final id = int.tryParse(cols[anilistCol]);
      if (bgm.isEmpty || id == null) continue;
      result[bgm] = id;
    }
    return jsonEncode(result);
  }

  /// Splits CSV rows per RFC 4180: commas inside quotes are not separators, and
  /// "" escapes to ".
  static List<List<String>> _splitCsvRows(String csv) {
    final rows = <List<String>>[];
    final field = StringBuffer();
    var row = <String>[];
    var inQuotes = false;
    for (var i = 0; i < csv.length; i++) {
      final c = csv[i];
      if (inQuotes) {
        if (c == '"') {
          if (i + 1 < csv.length && csv[i + 1] == '"') {
            field.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field.write(c);
        }
      } else if (c == '"') {
        inQuotes = true;
      } else if (c == ',') {
        row.add(field.toString());
        field.clear();
      } else if (c == '\r') {
      } else if (c == '\n') {
        row.add(field.toString());
        rows.add(row);
        field.clear();
        // Cannot use row.clear(): rows holds the same List reference, which
        // would wipe the earlier rows.
        row = <String>[];
      } else {
        field.write(c);
      }
    }
    if (field.isNotEmpty || row.isNotEmpty) {
      row.add(field.toString());
      rows.add(row);
    }
    return rows;
  }

  /// Looks up the AniList ID for bgmId; returns null when unmapped or not
  /// loaded.
  static int? lookup(int bgmId) => _cache?['$bgmId'];
}
