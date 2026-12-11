import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/bangumi/bangumi_data_snapshot.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/bangumi_tag.dart';
import 'package:kazumi/modules/bangumi/site_schedule.dart';
import 'package:kazumi/modules/bangumi/timeline_snapshot.dart';
import 'package:kazumi/services/anime_schedule/timeline_snapshot_service.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

BangumiItem _item(int id) => BangumiItem(
  id: id,
  type: 2,
  name: 'original$id',
  nameCn: '番剧$id',
  summary: '简介',
  airDate: '2026-10-03',
  airWeekday: 5,
  rank: 42,
  images: const {},
  tags: [BangumiTag(name: '科幻', count: 3, totalCount: 9)],
  alias: const ['别名'],
  ratingScore: 8.6,
  votes: 120,
  votesCount: List.generate(10, (i) => i),
  info: 'TV',
  metaTags: const ['原创', '日本'],
);

List<List<BangumiItem>> _calendar([List<int> ids = const [1]]) =>
    List.generate(7, (day) => day == 4 ? ids.map(_item).toList() : []);

class _Fixture {
  DateTime now = DateTime(2026, 12, 11, 12);
  String origin = 'direct';
  int calendars = 0;
  int platforms = 0;
  bool platformsFresh = true;
  final labelIds = <int>[];
  late Future<List<List<BangumiItem>>> Function(DateTime) calendar =
      (_) async => _calendar();
  late Future<BangumiDataSnapshot?> Function() platform = () async =>
      BangumiDataSnapshot(fetchedAt: now, items: const [], sites: const {});
  Future<Map<String, String>?> Function(int) labels = (_) async => {
    '2026-12-11': '第 3 话 · 标题',
  };
  String? Function(int, DateTime) fallback = (_, _) => '第 3 话 · 兜底';
  Map<int, Map<String, SiteSchedule>> Function(DateTime, BangumiDataSnapshot)
  week = (_, _) => {};

  TimelineSnapshotService create({
    Future<File> Function(String)? cacheFile,
    Future<void> Function()? loadLabelCache,
    Future<BangumiDataSnapshot?> Function()? reloadPlatforms,
  }) => TimelineSnapshotService(
    now: () => now,
    source: () => origin,
    cacheFile: cacheFile,
    loadLabelCache: loadLabelCache,
    reloadPlatforms: reloadPlatforms,
    platformsFresh: () => platformsFresh,
    loadCalendar: (season) {
      calendars++;
      return calendar(season);
    },
    loadPlatforms: () {
      platforms++;
      return platform();
    },
    loadLabels: (id) {
      labelIds.add(id);
      return labels(id);
    },
    fallbackLabel: (id, day) => fallback(id, day),
    buildWeek: (monday, data) => week(monday, data),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform originalPaths;
  setUpAll(() async {
    root = await Directory('tmp').absolute.createTemp('timeline-snapshot-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });
  tearDownAll(() async {
    PathProviderPlatform.instance = originalPaths;
    await root.delete(recursive: true);
  });

  Future<File> newCache() async {
    final directory = await root.createTemp('cache-');
    return File('${directory.path}/snapshot.json');
  }

  test(
    'current snapshot survives same-day reopening and process restart',
    () async {
      final fixture = _Fixture()..now = DateTime(2026, 12, 11, 1);
      final file = await newCache();
      final service = fixture.create(cacheFile: (_) async => file);
      final snapshot = await service.load(fixture.now);
      fixture.now = DateTime(2026, 12, 11, 23, 59);
      expect(await service.load(fixture.now), same(snapshot));
      final restarted = fixture.create(cacheFile: (_) async => file);
      expect(
        (await restarted.load(fixture.now)).preparedAt,
        snapshot.preparedAt,
      );
      expect(fixture.calendars, 1);
    },
  );

  test('historical season remains cached across days and restarts', () async {
    final fixture = _Fixture();
    final file = await newCache();
    final season = DateTime(2025, 4);
    final service = fixture.create(cacheFile: (_) async => file);
    final snapshot = await service.load(season);
    fixture.now = fixture.now.add(const Duration(days: 60));
    expect(await service.load(season), same(snapshot));
    expect(
      (await fixture.create(cacheFile: (_) async => file).load(season))
          .preparedAt,
      snapshot.preparedAt,
    );
    expect(fixture.calendars, 1);
    expect(fixture.platforms, 0);
    expect(fixture.labelIds, isEmpty);
  });

  test(
    'failed daily background refresh does not repeat on same-day visits',
    () async {
      final fixture = _Fixture();
      final service = fixture.create();
      final previous = await service.load(fixture.now);
      fixture.now = fixture.now.add(const Duration(days: 1));
      fixture.calendar = (_) async => throw const SocketException('offline');
      expect(await service.load(fixture.now), same(previous));
      await Future<void>.delayed(Duration.zero);
      fixture.now = fixture.now.add(const Duration(hours: 2));
      expect(await service.load(fixture.now), same(previous));
      expect(fixture.calendars, 2);
      await service.load(fixture.now, force: true);
      expect(fixture.calendars, 3);
    },
  );

  test('explicit retry can recheck platforms after a daily failure', () async {
    final fixture = _Fixture();
    var forced = 0;
    final service = fixture.create(
      reloadPlatforms: () async {
        forced++;
        return fixture.platform();
      },
    );
    await service.load(fixture.now);
    expect(forced, 0);
    await service.load(fixture.now, force: true);
    expect(forced, 1);
    expect(fixture.platforms, 1);
  });

  test(
    'warmUp and page load share calendar, platform and label preparation',
    () async {
      final fixture = _Fixture();
      final calendar = Completer<List<List<BangumiItem>>>();
      final platform = Completer<BangumiDataSnapshot?>();
      final labelCache = Completer<void>();
      fixture.calendar = (_) => calendar.future;
      fixture.platform = () => platform.future;
      final service = fixture.create(loadLabelCache: () => labelCache.future);
      final warming = service.warmUp();
      final loading = service.load(fixture.now);
      await Future<void>.delayed(Duration.zero);

      expect(fixture.calendars, 1);
      expect(fixture.platforms, 1);
      calendar.complete(_calendar());
      platform.complete(
        BangumiDataSnapshot(
          fetchedAt: fixture.now,
          items: const [],
          sites: const {},
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(fixture.labelIds, isEmpty);
      expect(service.cached(fixture.now), isNull);
      labelCache.complete();
      final snapshot = await loading;
      await warming;

      expect(snapshot.complete, isTrue);
      expect(fixture.labelIds, [1]);
      expect(service.cached(fixture.now), same(snapshot));
      expect(service.revision.value, 1);
    },
  );

  test(
    'publishes once only after all unique episode requests finish',
    () async {
      final fixture = _Fixture()..calendar = (_) async => _calendar([1, 2, 1]);
      final responses = <int, Completer<Map<String, String>?>>{};
      final fallbackDays = <DateTime>[];
      fixture.labels = (id) => (responses[id] = Completer()).future;
      fixture.fallback = (_, day) {
        fallbackDays.add(day);
        return '兜底';
      };
      final service = fixture.create();
      final loading = service.load(fixture.now);
      await Future<void>.delayed(Duration.zero);
      expect(responses.keys, [1, 2]);
      responses[1]!.complete({'2026-12-11': '第 1 话'});
      await Future<void>.delayed(Duration.zero);
      expect(service.cached(fixture.now), isNull);
      expect(service.revision.value, 0);
      responses[2]!.complete({});
      final snapshot = await loading;

      expect(snapshot.labels.keys, containsAll([1, 2]));
      expect(snapshot.labels[2], isEmpty);
      expect(fallbackDays, [fixture.now, fixture.now]);
      expect(service.revision.value, 1);
    },
  );

  test(
    'expired cache returns immediately while refresh remains pending',
    () async {
      final fixture = _Fixture();
      final service = fixture.create();
      final previous = await service.load(fixture.now);
      fixture.now = fixture.now.add(const Duration(days: 1));
      final response = Completer<List<List<BangumiItem>>>();
      fixture.calendar = (_) => response.future;

      expect(await service.load(fixture.now), same(previous));
      expect(response.isCompleted, isFalse);
      expect(fixture.calendars, 2);
      expect(service.cached(fixture.now), same(previous));
      final refreshed = service.load(fixture.now, force: true);
      response.complete(_calendar([2]));
      final current = await refreshed;
      expect(current.calendar.expand((day) => day).single.id, 2);
      expect(service.cached(fixture.now), same(current));
    },
  );

  test(
    'midnight bypasses quiet refresh throttling and rejects yesterday work',
    () async {
      final fixture = _Fixture()..now = DateTime(2026, 12, 10, 23);
      final service = fixture.create();
      final previous = await service.load(fixture.now);
      final yesterday = Completer<List<List<BangumiItem>>>();
      final today = Completer<List<List<BangumiItem>>>();
      fixture.calendar = (_) =>
          fixture.calendars == 2 ? yesterday.future : today.future;
      fixture.now = DateTime(2026, 12, 11, 23, 59, 40);

      expect(await service.load(fixture.now), same(previous));
      expect(fixture.calendars, 2);
      final oldRefresh = service.load(fixture.now, force: true);
      expect(yesterday.isCompleted, isFalse);
      fixture.now = DateTime(2026, 12, 12);
      expect(await service.load(fixture.now), same(previous));
      expect(fixture.calendars, 3);
      expect(today.isCompleted, isFalse);
      final newRefresh = service.load(fixture.now, force: true);
      today.complete(_calendar([3]));
      final current = await newRefresh;
      expect(current.preparedAt, fixture.now);
      expect(current.calendar[4].single.id, 3);

      yesterday.complete(_calendar([2]));
      expect(await oldRefresh, same(previous));
      expect(service.cached(fixture.now), same(current));
      expect(service.revision.value, 2);
      expect(fixture.labelIds, [1, 3]);
    },
  );

  test(
    'failed calendar refresh keeps the last object and disk contents',
    () async {
      final file = await newCache();
      final fixture = _Fixture();
      final service = fixture.create(cacheFile: (_) async => file);
      final previous = await service.load(fixture.now);
      final bytes = await file.readAsBytes();
      fixture.calendar = (_) async => throw const SocketException('offline');

      expect(await service.load(fixture.now, force: true), same(previous));
      expect(service.cached(fixture.now), same(previous));
      expect(await file.readAsBytes(), bytes);
      expect(service.revision.value, 1);
    },
  );

  for (final failure in ['null labels', 'throwing labels', 'null platforms']) {
    test('$failure cannot replace the last complete object or file', () async {
      final file = await newCache();
      final fixture = _Fixture();
      final service = fixture.create(cacheFile: (_) async => file);
      final previous = await service.load(fixture.now);
      final bytes = await file.readAsBytes();
      if (failure == 'null platforms') {
        fixture.platform = () async => null;
      } else {
        fixture.labels = (_) async {
          if (failure == 'throwing labels') throw StateError('offline');
          return null;
        };
      }

      expect(await service.load(fixture.now, force: true), same(previous));
      expect(service.cached(fixture.now), same(previous));
      expect(await file.readAsBytes(), bytes);
      expect(service.revision.value, 1);
    });
  }

  test(
    'first-load null supplements are unavailable and never persisted',
    () async {
      final file = await newCache();
      final fixture = _Fixture();
      fixture.labels = (_) async => null;
      fixture.platform = () async => null;
      final service = fixture.create(cacheFile: (_) async => file);
      final snapshot = await service.load(fixture.now);

      expect(snapshot.complete, isFalse);
      expect(snapshot.unavailableLabels, {1});
      expect(snapshot.labels, isEmpty);
      expect(snapshot.fallbackLabels, isEmpty);
      expect(snapshot.platformsAvailable, isFalse);
      expect(service.cached(fixture.now), isNull);
      expect(service.revision.value, 0);
      expect(await file.exists(), isFalse);
    },
  );

  test('legitimate empty labels are complete and persisted', () async {
    final file = await newCache();
    final fixture = _Fixture();
    fixture.labels = (_) async => {};
    fixture.fallback = (_, _) => null;
    final service = fixture.create(cacheFile: (_) async => file);
    final snapshot = await service.load(fixture.now);

    expect(snapshot.complete, isTrue);
    expect(snapshot.unavailableLabels, isEmpty);
    expect(snapshot.labels, {1: <String, String>{}});
    expect(
      TimelineSnapshot.decode(await file.readAsString())!.complete,
      isTrue,
    );
  });

  test(
    'stale platform fallback is unavailable and cannot replace complete data',
    () async {
      final file = await newCache();
      final fixture = _Fixture();
      final service = fixture.create(cacheFile: (_) async => file);
      final previous = await service.load(fixture.now);
      final bytes = await file.readAsBytes();
      fixture.platformsFresh = false;

      expect(await service.load(fixture.now, force: true), same(previous));
      expect(await file.readAsBytes(), bytes);
      final firstLoad = await fixture.create().load(fixture.now);
      expect(firstLoad.platformsAvailable, isFalse);
      expect(firstLoad.complete, isFalse);
    },
  );

  test(
    'chapter preparation runs while platform data is still pending',
    () async {
      final fixture = _Fixture();
      final platform = Completer<BangumiDataSnapshot?>();
      final label = Completer<Map<String, String>?>();
      fixture.platform = () => platform.future;
      fixture.labels = (_) => label.future;
      final service = fixture.create();
      final loading = service.load(fixture.now);
      await Future<void>.delayed(Duration.zero);

      expect(fixture.labelIds, [1]);
      expect(platform.isCompleted, isFalse);
      label.complete({});
      await Future<void>.delayed(Duration.zero);
      expect(service.cached(fixture.now), isNull);
      platform.complete(
        BangumiDataSnapshot(
          fetchedAt: fixture.now,
          items: const [],
          sites: const {},
        ),
      );
      expect((await loading).complete, isTrue);
    },
  );

  test('empty calendar succeeds even without platform data', () async {
    final fixture = _Fixture();
    fixture.calendar = (_) async => _calendar([]);
    fixture.platform = () async => null;
    final service = fixture.create();
    final snapshot = await service.load(fixture.now);

    expect(snapshot.complete, isTrue);
    expect(snapshot.calendar, hasLength(7));
    expect(snapshot.calendar.expand((day) => day), isEmpty);
    expect(fixture.labelIds, isEmpty);
    expect(service.cached(fixture.now), same(snapshot));
  });

  test('past season loads its calendar without current supplements', () async {
    final fixture = _Fixture();
    final service = fixture.create();
    final snapshot = await service.load(DateTime(2025, 4, 15));

    expect(snapshot.season, DateTime(2025, 4));
    expect(snapshot.complete, isTrue);
    expect(fixture.calendars, 1);
    expect(fixture.platforms, 0);
    expect(fixture.labelIds, isEmpty);
  });

  test(
    'restart restores display metadata and platforms without fetching',
    () async {
      final file = await newCache();
      final fixture = _Fixture();
      final airTime = DateTime(2026, 12, 11, 21, 30);
      fixture.week = (_, _) => {
        1: {
          '2026-12-11': SiteSchedule(
            airTime: airTime,
            platforms: const [
              SchedulePlatform(name: '测试平台', time: '21:30', regions: ['CN']),
            ],
          ),
        },
      };
      final first = fixture.create(cacheFile: (_) async => file);
      await first.load(fixture.now);
      fixture.calendar = (_) async => throw StateError('must restore');
      fixture.platform = () async => throw StateError('must restore');
      fixture.labels = (_) async => throw StateError('must restore');
      final restored = fixture.create(cacheFile: (_) async => file);
      final snapshot = await restored.load(fixture.now);
      final item = snapshot.calendar[4].single;

      expect(fixture.calendars, 1);
      expect(fixture.platforms, 1);
      expect(fixture.labelIds, [1]);
      expect(item.airWeekday, 5);
      expect(item.metaTags, ['原创', '日本']);
      expect(item.ratingScore, 8.6);
      expect(item.votes, 120);
      expect(item.votesCount, List.generate(10, (i) => i));
      expect(item.rank, 42);
      expect(item.tags.single.toJson(), _item(1).tags.single.toJson());
      expect(item.alias, ['别名']);
      expect(snapshot.labels[1], {'2026-12-11': '第 3 话 · 标题'});
      expect(snapshot.fallbackLabels[1], '第 3 话 · 兜底');
      final schedule = snapshot.week[1]!['2026-12-11']!;
      expect(schedule.airTime, airTime);
      expect(schedule.platforms.single.name, '测试平台');
      expect(schedule.platforms.single.time, '21:30');
      expect(schedule.platforms.single.regions, ['CN']);
      expect(snapshot.source, restored.source);
    },
  );

  test(
    'snapshot detaches mutable calendar items from loader results',
    () async {
      final fixture = _Fixture();
      final calendar = _calendar();
      fixture.calendar = (_) async => calendar;
      final snapshot = await fixture.create().load(fixture.now);
      final encoded = snapshot.encode();
      calendar[4].single.nameCn = '已被详情页更改';
      calendar[4].single.ratingScore = 1;
      calendar[4].single.votesCount[0] = 999;
      calendar[4].clear();

      expect(snapshot.calendar[4].single.nameCn, '番剧1');
      expect(snapshot.calendar[4].single.ratingScore, 8.6);
      expect(snapshot.encode(), encoded);
    },
  );

  for (final change in ['day', 'source']) {
    test(
      '$change change while saving rejects the result and leaves disk untouched',
      () async {
        final file = await newCache();
        final fixture = _Fixture();
        final saving = Completer<void>();
        final release = Completer<File>();
        var resolutions = 0;
        final service = fixture.create(
          cacheFile: (_) {
            if (++resolutions == 1) return Future.value(file);
            saving.complete();
            return release.future;
          },
        );
        final pending = service.load(fixture.now);
        final rejected = expectLater(pending, throwsA(isA<StateError>()));
        await saving.future;
        if (change == 'day') {
          fixture.now = fixture.now.add(const Duration(days: 1));
        } else {
          fixture.origin = 'mirror';
        }
        release.complete(file);
        await rejected;

        expect(service.cached(fixture.now), isNull);
        expect(service.revision.value, 0);
        expect(await file.exists(), isFalse);
      },
    );
  }

  test(
    'new day starts separate preparation instead of joining yesterday',
    () async {
      final fixture = _Fixture();
      final yesterday = Completer<List<List<BangumiItem>>>();
      final today = Completer<List<List<BangumiItem>>>();
      var requests = 0;
      fixture.calendar = (_) =>
          ++requests == 1 ? yesterday.future : today.future;
      final service = fixture.create();
      final old = service.load(fixture.now);
      final rejected = expectLater(old, throwsA(isA<StateError>()));
      await Future<void>.delayed(Duration.zero);
      fixture.now = fixture.now.add(const Duration(days: 1));
      final current = service.load(fixture.now);
      final completed = expectLater(
        current,
        completion(isA<TimelineSnapshot>()),
      );
      await Future<void>.delayed(Duration.zero);
      yesterday.complete(_calendar([1]));
      today.complete(_calendar([2]));
      await rejected;
      await completed;

      expect(requests, 2);
      expect(service.cached(fixture.now)!.calendar[4].single.id, 2);
      expect(service.cached(fixture.now)!.preparedAt, fixture.now);
    },
  );

  test('invalid snapshot metadata is rejected', () async {
    final fixture = _Fixture();
    final snapshot = await fixture.create().load(fixture.now);
    final data = jsonDecode(snapshot.encode()) as Map<String, dynamic>;
    expect(TimelineSnapshot.decode('not json'), isNull);
    for (final patch in [
      {'version': 999},
      {'complete': false},
      {'offset': 9999},
      {'calendar': []},
    ]) {
      expect(TimelineSnapshot.decode(jsonEncode({...data, ...patch})), isNull);
    }
  });

  test(
    'source change rejects a late response without replacing the new cache',
    () async {
      final fixture = _Fixture();
      final oldResponse = Completer<Map<String, String>?>();
      fixture.labels = (_) => fixture.origin == 'direct'
          ? oldResponse.future
          : Future.value({'2026-12-11': '新来源'});
      final service = fixture.create();
      final old = service.load(fixture.now);
      final rejected = expectLater(old, throwsA(isA<StateError>()));
      await Future<void>.delayed(Duration.zero);
      fixture.origin = 'mirror';
      final current = await service.load(fixture.now);
      oldResponse.complete({'2026-12-11': '旧来源'});
      await rejected;

      expect(service.cached(fixture.now), same(current));
      expect(current.labels[1], {'2026-12-11': '新来源'});
      expect(service.revision.value, 1);
    },
  );

  test(
    'crossing midnight rejects unfinished work and allows a new day retry',
    () async {
      final fixture = _Fixture();
      final response = Completer<Map<String, String>?>();
      fixture.labels = (_) => response.future;
      final service = fixture.create();
      final old = service.load(fixture.now);
      final rejected = expectLater(old, throwsA(isA<StateError>()));
      await Future<void>.delayed(Duration.zero);
      fixture.now = fixture.now.add(const Duration(days: 1));
      response.complete({});
      await rejected;

      expect(service.cached(fixture.now), isNull);
      expect(service.revision.value, 0);
      final current = await service.load(fixture.now);
      expect(current.preparedAt, fixture.now);
      expect(service.revision.value, 1);
    },
  );
}
