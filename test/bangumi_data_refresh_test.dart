import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/anime_schedule/bangumi_data_service.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform originalPaths;
  late File cacheFile;
  late DateTime now;
  late String source;
  late List<(String, Options)> requests;
  late Future<Response<String>> Function(String, Options) respond;

  BangumiDataService service({Future<File> Function()? resolve}) =>
      BangumiDataService.forTesting(
        now: () => now,
        sourceUrl: () => source,
        resolveCacheFile: resolve ?? (() async => cacheFile),
        fetch: (url, options) {
          requests.add((url, options));
          return respond(url, options);
        },
      );

  Future<Map<String, dynamic>> payload() async =>
      jsonDecode(await cacheFile.readAsString()) as Map<String, dynamic>;

  setUpAll(() async {
    root = await Directory('tmp').absolute.createTemp('bangumi-data-refresh-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });
  tearDownAll(() async {
    PathProviderPlatform.instance = originalPaths;
    await root.delete(recursive: true);
  });
  setUp(() async {
    final directory = await root.createTemp('cache-');
    cacheFile = File('${directory.path}/bangumi_data.json');
    now = DateTime(2026, 12, 11, 0, 5);
    source = 'https://source.test/data.json';
    requests = [];
    respond = (url, _) async => _response(url, _raw(now));
  });

  test('same local day remains fresh across restart until midnight', () async {
    const modified = 'Fri, 11 Dec 2026 00:00:00 GMT';
    final raw = _raw(now);
    respond = (url, _) async => _response(
      url,
      raw,
      headers: {
        'etag': ['"v1"'],
        'last-modified': [modified],
      },
    );
    final first = await service().prepare();
    expect(first, isNotNull);
    expect(requests.single.$2.headers, isNot(contains('if-none-match')));
    expect(requests.single.$2.validateStatus!(304), isTrue);
    expect(requests.single.$2.validateStatus!(500), isFalse);
    now = DateTime(2026, 12, 11, 23, 59);
    final restarted = service();
    expect((await restarted.prepare())!.fetchedAt, first!.fetchedAt);
    expect(restarted.isFresh, isTrue);
    expect(requests, hasLength(1));

    now = DateTime(2026, 12, 12);
    respond = (url, _) async => _response(url, 'ignored 304 body', status: 304);
    final nextDay = service();
    final unchanged = await nextDay.prepare();
    expect(unchanged!.fetchedAt, first.fetchedAt);
    expect(nextDay.isFresh, isTrue);
    expect(nextDay.revision.value, 1);
    expect(requests.last.$2.headers!['if-none-match'], '"v1"');
    expect(requests.last.$2.headers!['if-modified-since'], modified);
    final saved = await payload();
    expect(saved['raw'], raw);
    expect(saved['checkedAt'], now.millisecondsSinceEpoch);
    expect(saved['prunedAt'], now.millisecondsSinceEpoch);
    expect(
      (saved['snapshot'] as Map)['at'],
      first.fetchedAt.millisecondsSinceEpoch,
    );
    now = DateTime(2026, 12, 12, 23, 59);
    await service().prepare();
    expect(requests, hasLength(2));
  });

  test(
    'unchanged raw data restores excluded future entries on each new day',
    () async {
      final initial = now;
      final raw = _raw(initial, future: initial.add(const Duration(days: 401)));
      respond = (url, _) async => _response(
        url,
        raw,
        headers: {
          'etag': ['"stable"'],
        },
      );
      final first = await service().prepare();
      expect(first!.items.map((item) => item.bgmId), [1]);
      now = now.add(const Duration(days: 1));
      respond = (url, _) async => _response(url, 'not JSON', status: 304);
      final nextDay = service();
      final expanded = await nextDay.prepare();
      expect(expanded!.items.map((item) => item.bgmId), [1, 2]);
      expect(expanded.fetchedAt, first.fetchedAt);
      expect(requests.last.$2.headers!['if-none-match'], '"stable"');
      expect((await payload())['prunedAt'], now.millisecondsSinceEpoch);
      now = now.add(const Duration(days: 30));
      await service().prepare();
      expect(requests.last.$2.headers!['if-none-match'], '"stable"');
      expect(requests, hasLength(3));
    },
  );

  test(
    'offline daily pruning retains validation age and suppresses retries after restart',
    () async {
      final initial = now;
      respond = (url, _) async => _response(
        url,
        _raw(initial, future: initial.add(const Duration(days: 401))),
        headers: {
          'etag': ['"stable"'],
        },
      );
      final first = await service().prepare();
      final checkedAt = (await payload())['checkedAt'];
      now = now.add(const Duration(days: 1));
      respond = (_, _) async => throw StateError('offline');
      final active = service();
      final fallback = await active.prepare();
      expect(fallback!.items.map((item) => item.bgmId), [1, 2]);
      expect(fallback.fetchedAt, first!.fetchedAt);
      expect(active.isFresh, isFalse);
      expect((await payload())['checkedAt'], checkedAt);
      expect((await payload())['prunedAt'], now.millisecondsSinceEpoch);
      expect(await active.prepare(), same(fallback));
      final restarted = service();
      expect((await restarted.prepare())!.items.map((item) => item.bgmId), [
        1,
        2,
      ]);
      expect(restarted.isFresh, isFalse);
      expect(requests, hasLength(2));
      respond = (url, _) async => _response(url, '', status: 304);
      await restarted.prepare(force: true);
      expect(restarted.isFresh, isTrue);
      expect(requests, hasLength(3));
    },
  );

  test(
    'a failed first attempt is suppressed without cache until force or next day',
    () async {
      respond = (_, _) async => throw StateError('offline');
      final active = service();
      expect(await active.prepare(), isNull);
      expect(await active.prepare(), isNull);
      expect(await service().prepare(), isNull);
      expect(requests, hasLength(1));
      expect((await payload())['checkedAt'], isNull);
      expect((await payload())['snapshot'], isNull);
      now = now.add(const Duration(days: 1));
      respond = (url, _) async => _response(url, _raw(now));
      expect(await service().prepare(), isNotNull);
      expect(requests, hasLength(2));
    },
  );

  test(
    'clock rollback cannot mark future checks fresh and still permits a forced retry',
    () async {
      now = DateTime(2026, 12, 11, 12);
      respond = (url, _) async => _response(
        url,
        _raw(now),
        headers: {
          'etag': ['"v1"'],
        },
      );
      final active = service();
      final first = await active.prepare();
      now = now.subtract(const Duration(hours: 1));
      expect(active.isFresh, isFalse);
      respond = (_, _) async => throw StateError('offline');
      final fallback = await active.prepare();
      expect(fallback!.fetchedAt, first!.fetchedAt);
      expect(active.isFresh, isFalse);
      expect(await active.prepare(), same(fallback));
      expect(requests, hasLength(2));
      respond = (url, _) async => _response(url, '', status: 304);
      await active.prepare(force: true);
      expect(active.isFresh, isTrue);
      expect(requests.last.$2.headers!['if-none-match'], '"v1"');
    },
  );

  test(
    'local loading and refresh share one request for overlapping callers',
    () async {
      final resolved = Completer<File>();
      final response = Completer<Response<String>>();
      final started = Completer<void>();
      var reads = 0;
      final active = service(
        resolve: () {
          reads++;
          return resolved.future;
        },
      );
      respond = (_, _) {
        started.complete();
        return response.future;
      };
      final local = active.ensureLoaded();
      final first = active.prepare();
      final second = active.prepare();
      final refresh = active.refreshInBackground();
      expect(reads, 1);
      expect(requests, isEmpty);
      resolved.complete(cacheFile);
      await started.future;
      expect(requests, hasLength(1));
      response.complete(_response(source, _raw(now)));
      await local;
      final snapshots = await Future.wait([first, second]);
      await refresh;
      expect(identical(snapshots.first, snapshots.last), isTrue);
      expect(active.revision.value, 1);
    },
  );

  test(
    'late old-source response cannot replace current raw, validators or snapshot',
    () async {
      final response = Completer<Response<String>>();
      final started = Completer<void>();
      final oldSource = source;
      respond = (_, _) {
        started.complete();
        return response.future;
      };
      final active = service();
      final old = active.prepare();
      await started.future;
      source = 'https://new.test/data.json';
      respond = (url, options) async {
        expect(options.headers, isNot(contains('if-none-match')));
        return _response(url, _raw(now, id: 2));
      };
      expect((await active.prepare())!.items.single.bgmId, 2);
      final saved = await cacheFile.readAsString();
      response.complete(_response(oldSource, _raw(now)));
      expect(await old, isNull);
      expect(active.snapshot!.items.single.bgmId, 2);
      expect(await cacheFile.readAsString(), saved);
      expect((await service().prepare())!.items.single.bgmId, 2);
      expect(requests, hasLength(2));
    },
  );

  test(
    'switching back does not revive an earlier request or repeat its attempt',
    () async {
      final response = Completer<Response<String>>();
      final started = Completer<void>();
      final original = source;
      respond = (_, _) {
        started.complete();
        return response.future;
      };
      final active = service();
      final old = active.prepare();
      await started.future;
      source = 'https://other.test/data.json';
      expect(active.snapshot, isNull);
      source = original;
      expect(await active.prepare(), isNull);
      expect(requests, hasLength(1));
      respond = (url, _) async => _response(url, _raw(now, id: 3));
      expect((await active.prepare(force: true))!.items.single.bgmId, 3);
      response.complete(_response(original, _raw(now)));
      expect(await old, isNull);
      expect(active.snapshot!.items.single.bgmId, 3);
    },
  );

  test(
    'invalid responses preserve good raw data, validators and successful check date',
    () async {
      respond = (url, _) async => _response(
        url,
        _raw(now),
        headers: {
          'etag': ['"good"'],
        },
      );
      final active = service();
      await active.prepare();
      final saved = await payload();
      now = now.add(const Duration(days: 1));
      for (final body in [
        '<html>failure</html>',
        '{"siteMeta":{},"items":[]}',
        '',
      ]) {
        respond = (url, _) async => _response(
          url,
          body,
          headers: {
            'etag': ['"bad"'],
          },
        );
        final fallback = await active.prepare(force: true);
        expect(fallback!.items.single.bgmId, 1);
        final current = await payload();
        expect(current['raw'], saved['raw']);
        expect(current['checkedAt'], saved['checkedAt']);
        expect(current['etag'], '"good"');
        expect(active.isFresh, isFalse);
      }
      expect(requests, hasLength(4));
    },
  );

  test(
    'failed changed source preserves old payload and its retry suppression',
    () async {
      final oldSource = source;
      final active = service();
      await active.prepare();
      final saved = await payload();
      source = 'https://unavailable.test/data.json';
      expect(active.isFresh, isFalse);
      respond = (_, _) async => throw StateError('offline');
      expect(await active.prepare(), isNull);
      expect(active.snapshot, isNull);
      final current = await payload();
      expect(current['source'], oldSource);
      expect(current['raw'], saved['raw']);
      expect(current['snapshot'], saved['snapshot']);
      expect(await service().prepare(), isNull);
      expect(requests, hasLength(2));
      source = oldSource;
      expect((await service().prepare())!.items.single.bgmId, 1);
      expect(requests, hasLength(2));
    },
  );

  for (final legacy in ['snapshot only', 'metadata without raw']) {
    test(
      '$legacy migrates with an unconditional request even on the same day',
      () async {
        final first = await service().prepare();
        final saved = await payload();
        if (legacy == 'snapshot only') {
          await cacheFile.writeAsString(first!.encode());
        } else {
          saved['cacheVersion'] = 1;
          saved.remove('raw');
          saved.remove('prunedAt');
          saved.remove('attemptedAt');
          await cacheFile.writeAsString(jsonEncode(saved));
        }
        requests.clear();
        final active = service();
        expect(await active.ensureLoaded(), isNotNull);
        expect(active.isFresh, isFalse);
        respond = (url, options) async {
          expect(options.headers, isNot(contains('if-none-match')));
          return _response(url, _raw(now, id: 2));
        };
        expect((await active.prepare())!.items.single.bgmId, 2);
        expect((await payload())['cacheVersion'], 2);
        expect((await payload())['raw'], isNotNull);
        await service().prepare();
        expect(requests, hasLength(1));
      },
    );
  }

  test(
    'unverified legacy data cannot become confirmed after failed migration',
    () async {
      final first = await service().prepare();
      await cacheFile.writeAsString(first!.encode());
      requests.clear();
      respond = (_, _) async => throw StateError('offline');
      final active = service();
      expect(await active.prepare(), isNull);
      expect(await service().prepare(), isNull);
      expect(requests, hasLength(1));
      respond = (url, _) async => _response(url, _raw(now));
      expect(await service().prepare(force: true), isNotNull);
      expect(requests, hasLength(2));
    },
  );

  test(
    'unexpected 304 without raw data records only the unsuccessful attempt',
    () async {
      respond = (url, _) async => _response(url, '', status: 304);
      final active = service();
      expect(await active.prepare(), isNull);
      expect((await payload())['checkedAt'], isNull);
      expect(await service().prepare(), isNull);
      expect(requests, hasLength(1));
      respond = (url, _) async => _response(url, _raw(now));
      expect(await active.prepare(force: true), isNotNull);
    },
  );

  test(
    'source change during successful persistence cannot overwrite new cache',
    () async {
      final resolvingWrite = Completer<void>();
      final oldWrite = Completer<File>();
      var resolutions = 0;
      final active = service(
        resolve: () {
          if (++resolutions == 3) {
            resolvingWrite.complete();
            return oldWrite.future;
          }
          return Future.value(cacheFile);
        },
      );
      final old = active.prepare();
      await resolvingWrite.future;
      source = 'https://new-source.test/data.json';
      respond = (url, _) async => _response(url, _raw(now, id: 2));
      expect((await active.prepare())!.items.single.bgmId, 2);
      final saved = await cacheFile.readAsString();
      oldWrite.complete(cacheFile);
      expect(await old, isNull);
      expect(await cacheFile.readAsString(), saved);
      expect(active.snapshot!.items.single.bgmId, 2);
    },
  );

  test(
    'corrupt cache permits forced recovery without repeating automatic failures',
    () async {
      await cacheFile.writeAsString('{truncated');
      respond = (_, _) async => throw StateError('offline');
      final active = service();
      expect(await active.prepare(), isNull);
      expect(await service().prepare(), isNull);
      expect((await payload())['snapshot'], isNull);
      respond = (url, _) async => _response(url, _raw(now));
      expect(await active.prepare(force: true), isNotNull);
      expect(await service().prepare(), isNotNull);
      expect(requests, hasLength(2));
    },
  );

  test(
    'failed successful-write retains old data and suppresses automatic retry',
    () async {
      await service().prepare();
      final saved = await payload();
      now = now.add(const Duration(days: 1));
      var resolutions = 0;
      final active = service(
        resolve: () async {
          if (++resolutions == 3) {
            throw FileSystemException('write unavailable');
          }
          return cacheFile;
        },
      );
      respond = (url, _) async => _response(url, _raw(now, id: 2));
      expect((await active.prepare())!.items.single.bgmId, 1);
      expect((await payload())['raw'], saved['raw']);
      expect((await payload())['checkedAt'], saved['checkedAt']);
      expect((await active.prepare())!.items.single.bgmId, 1);
      expect(requests, hasLength(2));
      expect((await active.prepare(force: true))!.items.single.bgmId, 2);
      expect(requests, hasLength(3));
    },
  );

  test('Last-Modified alone supports next-day conditional refresh', () async {
    const modified = 'Fri, 11 Dec 2026 00:00:00 GMT';
    respond = (url, _) async => _response(
      url,
      _raw(now),
      headers: {
        'last-modified': [modified],
      },
    );
    final first = await service().prepare();
    now = now.add(const Duration(days: 1));
    respond = (url, _) async => _response(url, '', status: 304);
    final restarted = service();
    expect((await restarted.prepare())!.fetchedAt, first!.fetchedAt);
    expect(restarted.isFresh, isTrue);
    expect(requests.last.$2.headers!['if-modified-since'], modified);
    expect(requests.last.$2.headers, isNot(contains('if-none-match')));
  });
}

Response<String> _response(
  String url,
  String data, {
  int status = 200,
  Map<String, List<String>> headers = const {},
}) => Response<String>(
  requestOptions: RequestOptions(path: url),
  statusCode: status,
  data: data,
  headers: Headers.fromMap(headers),
);

String _raw(DateTime date, {int id = 1, DateTime? future}) => jsonEncode({
  'siteMeta': {
    'bangumi': {'title': 'Bangumi', 'type': 'info'},
    'test': {'title': 'Platform', 'type': 'onair'},
  },
  'items': [_item(id, date), if (future != null) _item(2, future)],
});

Map<String, Object> _item(int id, DateTime date) => {
  'title': 'Anime $id',
  'begin': date.toUtc().toIso8601String(),
  'broadcast': 'R/${date.toUtc().toIso8601String()}/P7D',
  'sites': [
    {'site': 'bangumi', 'id': '$id'},
    {
      'site': 'test',
      'id': '$id',
      'broadcast': 'R/${date.toUtc().toIso8601String()}/P7D',
    },
  ],
};
