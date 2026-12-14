import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/bangumi/episode_item.dart';
import 'package:kazumi/services/anime_schedule/episode_label_service.dart';

EpisodeInfo _chapter(num number, String title, String date, {int type = 0}) =>
    EpisodeInfo(
      id: number.toInt(),
      episode: number,
      type: type,
      name: '',
      nameCn: title,
      airDate: date,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 5, 12);
  late Directory tempRoot;
  setUpAll(() async {
    tempRoot = await Directory('tmp').createTemp('episode-fallback-');
  });
  tearDownAll(() async {
    await tempRoot.delete(recursive: true);
  });

  test('scheduled date label wins over fallback label', () {
    const labels = {'2026-12-05': '第 3 话 · 日期命中'};
    expect(
      EpisodeLabelService.resolveLabel(
        labels,
        DateTime.utc(2026, 12, 5, 12),
        '第 2 话 · 兜底',
      ),
      '第 3 话 · 日期命中',
    );
    expect(
      EpisodeLabelService.resolveLabel(labels, null, '第 2 话 · 兜底'),
      '第 2 话 · 兜底',
    );
  });

  test('known episode matches only the indexed main episode', () async {
    final service = EpisodeLabelService.inMemory(
      now: () => now,
      fetchEpisodes: (_) async => [
        _chapter(8, '08', ''),
        _chapter(11, '同集特别篇', '2026-12-05', type: 1),
        _chapter(11, '对应正片', ''),
        _chapter(12, '另一集', '2026-12-05'),
      ],
    );

    final dateLabels = await service.loadWithEpisodeIndex(1);

    expect(dateLabels!['2026-12-05'], contains('同集特别篇'));
    expect(service.fallbackLabelFor(1, episode: 8), '第 8 话');
    expect(service.fallbackLabelFor(1, episode: 11), '第 11 话 · 对应正片');
    expect(service.fallbackLabelFor(1, episode: 99), isNull);
  });

  test('unknown episode selects latest aired main episode only', () async {
    final service = EpisodeLabelService.inMemory(
      now: () => now,
      fetchEpisodes: (_) async => [
        _chapter(1, '较早', '2026-11-28'),
        _chapter(4, '未来', '2026-12-06'),
        _chapter(9, '未定日期', ''),
        _chapter(8, '无效日期', '2026-13-40'),
        _chapter(2, '今天较早集', '2026-12-05'),
        _chapter(3, '今天较晚集', '2026-12-05'),
        _chapter(99, '特别篇', '2026-12-05', type: 1),
        _chapter(100, '片头曲', '2026-12-05', type: 2),
        _chapter(101, '片尾曲', '2026-12-05', type: 3),
      ],
    );

    await service.loadWithEpisodeIndex(1);

    expect(service.fallbackLabelFor(1), '第 3 话 · 今天较晚集');
    expect(
      service.fallbackLabelFor(1, now: DateTime(2026, 11, 29)),
      '第 1 话 · 较早',
    );
  });

  test(
    'future and undated chapters alone are not treated as recently aired',
    () async {
      final service = EpisodeLabelService.inMemory(
        now: () => now,
        fetchEpisodes: (_) async => [
          _chapter(1, '未来', '2026-12-06'),
          _chapter(2, '未定日期', ''),
        ],
      );

      await service.loadWithEpisodeIndex(1);

      expect(service.fallbackLabelFor(1), isNull);
      expect(service.fallbackLabelFor(1, episode: 1), '第 1 话 · 未来');
    },
  );

  test(
    'legacy date labels survive offline index upgrade and retry successfully',
    () async {
      final temp = await tempRoot.createTemp('episode-label-legacy-');
      final cacheFile = File('${temp.path}/episode_labels.json');
      var offline = true;
      var requests = 0;
      final service = EpisodeLabelService.inMemory(
        now: () => now,
        resolveCacheFile: () async => cacheFile,
        fetchEpisodes: (_) async {
          requests++;
          if (offline) throw StateError('offline');
          return [_chapter(1, '补齐索引标题', '2026-12-05')];
        },
      );
      try {
        await cacheFile.writeAsString(
          jsonEncode({
            'source': 'test',
            'entries': {
              '7': {
                'at': now.millisecondsSinceEpoch,
                'labels': {'2026-12-05': '旧版日期标题'},
              },
            },
          }),
        );
        await service.ensureLoaded();

        final store = EpisodeLabelsStore(loader: service.loadWithEpisodeIndex);
        store.merge(service.cachedLabels([7]));
        expect(service.episodeIndexesToRefresh([7]), {7});
        await store.loadAll(service.episodeIndexesToRefresh([7]));
        expect(requests, 1);
        expect(store.labels[7], {'2026-12-05': '旧版日期标题'});
        expect(
          EpisodeLabelService.resolveLabel(
            store.labels[7],
            DateTime.utc(2026, 12, 5, 12),
            null,
          ),
          '旧版日期标题',
        );

        offline = false;
        await store.loadAll(service.episodeIndexesToRefresh([7]));
        expect(requests, 2);
        expect(service.episodeIndexesToRefresh([7]), isEmpty);
        expect(service.fallbackLabelFor(7, episode: 1), '第 1 话 · 补齐索引标题');
        expect(store.labels[7], {'2026-12-05': '第 1 话 · 补齐索引标题'});
        await service.flushForTesting();

        final restored = EpisodeLabelService.inMemory(
          now: () => now,
          resolveCacheFile: () async => cacheFile,
          fetchEpisodes: (_) async => throw StateError('must use disk cache'),
        );
        await restored.ensureLoaded();
        expect(restored.episodeIndexesToRefresh([7]), isEmpty);
        expect(restored.fallbackLabelFor(7, episode: 1), '第 1 话 · 补齐索引标题');
      } finally {
        await service.flushForTesting();
        await temp.delete(recursive: true);
      }
    },
  );

  test('failed requests stay distinct from successful empty indexes', () async {
    var fail = true;
    var requests = 0;
    final service = EpisodeLabelService.inMemory(
      now: () => now,
      fetchEpisodes: (_) async {
        requests++;
        if (fail) throw StateError('offline');
        return [];
      },
    );

    expect(await service.loadWithEpisodeIndex(1), isNull);
    expect(service.cachedLabels([1]), isEmpty);
    expect(service.episodeIndexesToRefresh([1]), {1});

    fail = false;
    expect(await service.loadWithEpisodeIndex(1), isEmpty);
    expect(service.cachedLabels([1]), {1: <String, String>{}});
    expect(service.episodeIndexesToRefresh([1]), isEmpty);
    expect(await service.loadWithEpisodeIndex(1), isEmpty);
    expect(requests, 2);
  });

  test(
    'source change invalidates cached labels and fallback indexes',
    () async {
      var source = 'direct';
      final service = EpisodeLabelService.inMemory(
        now: () => now,
        source: () => source,
        fetchEpisodes: (_) async => [_chapter(1, source, '2026-12-05')],
      );

      await service.loadWithEpisodeIndex(1);
      expect(service.fallbackLabelFor(1), '第 1 话 · direct');
      source = 'mirror';
      expect(service.fallbackLabelFor(1), isNull);
      expect(service.cachedLabels([1]), isEmpty);
      expect(service.episodeIndexesToRefresh([1]), {1});
      await service.loadWithEpisodeIndex(1);
      expect(service.fallbackLabelFor(1), '第 1 话 · mirror');

      source = 'direct';
      expect(service.cachedLabels([1]), isEmpty);
    },
  );

  testWidgets('old source completion cannot replace or untrack a new request', (
    tester,
  ) async {
    var source = 'direct';
    final responses = <String, Completer<List<EpisodeInfo>>>{};
    final service = EpisodeLabelService.inMemory(
      now: () => now,
      source: () => source,
      fetchEpisodes: (_) =>
          (responses[source] = Completer<List<EpisodeInfo>>()).future,
    );

    final old = service.loadWithEpisodeIndex(1);
    await tester.pump();
    source = 'mirror';
    final current = service.loadWithEpisodeIndex(1);
    await tester.pump();
    responses['direct']!.complete([_chapter(1, '旧源', '2026-12-05')]);
    await tester.pump();

    expect(await old, isNull);
    expect(service.cachedLabels([1]), isEmpty);
    expect(service.loadWithEpisodeIndex(1), same(current));
    responses['mirror']!.complete([_chapter(2, '新源', '2026-12-05')]);
    await tester.pump();
    expect(await current, {'2026-12-05': '第 2 话 · 新源'});
    expect(service.fallbackLabelFor(1), '第 2 话 · 新源');
  });

  testWidgets('switching back to a source still rejects its older generation', (
    tester,
  ) async {
    var source = 'direct';
    final responses = <Completer<List<EpisodeInfo>>>[];
    final service = EpisodeLabelService.inMemory(
      now: () => now,
      source: () => source,
      fetchEpisodes: (_) {
        final response = Completer<List<EpisodeInfo>>();
        responses.add(response);
        return response.future;
      },
    );

    final old = service.loadWithEpisodeIndex(1);
    await tester.pump();
    source = 'mirror';
    expect(service.cachedLabels([1]), isEmpty);
    source = 'direct';
    final current = service.loadWithEpisodeIndex(1);
    await tester.pump();
    responses.last.complete([_chapter(2, '新一轮', '2026-12-05')]);
    await tester.pump();
    await current;
    responses.first.complete([_chapter(1, '旧一轮', '2026-12-05')]);
    await tester.pump();

    expect(await old, isNull);
    expect(service.fallbackLabelFor(1), '第 2 话 · 新一轮');
  });

  testWidgets('queued requests from an obsolete source never start', (
    tester,
  ) async {
    var source = 'direct';
    final responses = <int, Completer<List<EpisodeInfo>>>{};
    final service = EpisodeLabelService.inMemory(
      now: () => now,
      source: () => source,
      fetchEpisodes: (id) =>
          (responses[id] = Completer<List<EpisodeInfo>>()).future,
    );

    final old = [
      for (var id = 1; id <= 5; id++) service.loadWithEpisodeIndex(id),
    ];
    await tester.pump();
    expect(responses.keys, [1, 2, 3, 4]);
    source = 'mirror';
    final current = service.loadWithEpisodeIndex(6);
    responses[1]!.complete([]);
    await tester.pump();
    expect(responses.containsKey(5), isFalse);
    expect(responses.containsKey(6), isTrue);

    for (final id in [2, 3, 4, 6]) {
      responses[id]!.complete([]);
    }
    await tester.pump();
    expect(await Future.wait(old), everyElement(isNull));
    expect(await current, isEmpty);
    expect(service.cachedLabels([1, 2, 3, 4, 5, 6]), {6: <String, String>{}});
  });

  test(
    'disk cache records source and rejects unknown or mismatched sources',
    () async {
      final temp = await tempRoot.createTemp('episode-label-source-');
      final cacheFile = File('${temp.path}/episode_labels.json');
      var source = 'direct';
      EpisodeLabelService createService() => EpisodeLabelService.inMemory(
        now: () => now,
        source: () => source,
        resolveCacheFile: () async => cacheFile,
        fetchEpisodes: (_) async => [_chapter(1, '已缓存', '2026-12-05')],
      );
      final service = createService();
      await service.loadWithEpisodeIndex(1);
      await service.flushForTesting();
      final persisted = jsonDecode(await cacheFile.readAsString()) as Map;
      expect(persisted['source'], 'direct');

      final restored = createService();
      await restored.ensureLoaded();
      expect(restored.fallbackLabelFor(1), '第 1 话 · 已缓存');
      source = 'mirror';
      await restored.ensureLoaded();
      expect(restored.cachedLabels([1]), isEmpty);
      expect(restored.fallbackLabelFor(1), isNull);

      await cacheFile.writeAsString(jsonEncode(persisted['entries']));
      source = 'direct';
      final legacy = createService();
      await legacy.ensureLoaded();
      expect(legacy.cachedLabels([1]), isEmpty);
      expect(legacy.episodeIndexesToRefresh([1]), {1});
    },
  );

  test(
    'a disk read from an old source cannot publish after a source change',
    () async {
      final temp = await tempRoot.createTemp('episode-label-read-source-');
      final cacheFile = File('${temp.path}/episode_labels.json');
      await cacheFile.writeAsString(
        jsonEncode({
          'source': 'direct',
          'entries': {
            '1': {
              'at': now.millisecondsSinceEpoch,
              'labels': {'2026-12-05': '旧源磁盘'},
            },
          },
        }),
      );
      var source = 'direct';
      var resolves = 0;
      final oldFile = Completer<File>();
      final service = EpisodeLabelService.inMemory(
        now: () => now,
        source: () => source,
        resolveCacheFile: () =>
            ++resolves == 1 ? oldFile.future : Future.value(cacheFile),
        fetchEpisodes: (_) async => [],
      );

      final old = service.ensureLoaded();
      source = 'mirror';
      await service.ensureLoaded();
      oldFile.complete(cacheFile);
      await old;

      expect(service.cachedLabels([1]), isEmpty);
    },
  );

  test(
    'an old-source disk write cannot overwrite a new-source cache',
    () async {
      final temp = await tempRoot.createTemp('episode-label-write-source-');
      final cacheFile = File('${temp.path}/episode_labels.json');
      var source = 'direct';
      var resolves = 0;
      final oldFile = Completer<File>();
      final service = EpisodeLabelService.inMemory(
        now: () => now,
        source: () => source,
        resolveCacheFile: () =>
            ++resolves == 1 ? oldFile.future : Future.value(cacheFile),
        fetchEpisodes: (_) async => [_chapter(1, source, '2026-12-05')],
      );

      await service.loadWithEpisodeIndex(1);
      source = 'mirror';
      await service.loadWithEpisodeIndex(1);
      oldFile.complete(cacheFile);
      await service.flushForTesting();

      final persisted = jsonDecode(await cacheFile.readAsString()) as Map;
      expect(persisted['source'], 'mirror');
      final restored = EpisodeLabelService.inMemory(
        now: () => now,
        source: () => source,
        resolveCacheFile: () async => cacheFile,
        fetchEpisodes: (_) async => throw StateError('must use disk'),
      );
      await restored.ensureLoaded();
      expect(restored.fallbackLabelFor(1), '第 1 话 · mirror');
    },
  );

  test(
    'index refresh includes uncached, legacy and previous-day IDs',
    () async {
      var current = DateTime(2026, 12, 5, 23, 59);
      var requests = 0;
      final service = EpisodeLabelService.inMemory(
        now: () => current,
        fetchEpisodes: (id) async {
          requests++;
          return id == 2 ? [] : [_chapter(1, '标题', '2026-12-05')];
        },
      );
      service.debugLoadLegacyCache(1, current, const {'2026-12-05': '旧缓存'});

      expect(service.episodeIndexesToRefresh([1, 2, 3]), {1, 2, 3});
      await service.loadWithEpisodeIndex(2);
      await service.loadWithEpisodeIndex(3);
      expect(service.episodeIndexesToRefresh([1, 2, 3]), {1});

      current = DateTime(2026, 12, 6);
      expect(service.episodeIndexesToRefresh([1, 2, 3]), {1, 2, 3});
      await service.loadWithEpisodeIndex(2);
      await service.loadWithEpisodeIndex(3);
      expect(requests, 4);
      expect(service.episodeIndexesToRefresh([1, 2, 3]), {1});
    },
  );

  for (final empty in [false, true]) {
    test(
      'same-day restart reuses ${empty ? 'empty' : 'populated'} indexes',
      () async {
        final temp = await tempRoot.createTemp('episode-label-daily-');
        final cacheFile = File('${temp.path}/episode_labels.json');
        var current = DateTime(2026, 12, 5, 0, 1);
        var requests = 0;
        EpisodeLabelService createService() => EpisodeLabelService.inMemory(
          now: () => current,
          resolveCacheFile: () async => cacheFile,
          fetchEpisodes: (_) async {
            requests++;
            return empty ? [] : [_chapter(1, '缓存标题', '2026-12-05')];
          },
        );
        final service = createService();
        final labels = await service.loadWithEpisodeIndex(1);
        await service.flushForTesting();
        current = DateTime(2026, 12, 5, 23, 59);
        final restored = createService();
        await restored.ensureLoaded();

        expect(restored.episodeIndexesToRefresh([1]), isEmpty);
        expect(await restored.loadWithEpisodeIndex(1), labels);
        expect(await restored.load(1), labels);
        expect(requests, 1);
        await restored.flushForTesting();
      },
    );
  }

  test(
    'old disk labels remain available offline without becoming fresh',
    () async {
      final temp = await tempRoot.createTemp('episode-label-stale-');
      final cacheFile = File('${temp.path}/episode_labels.json');
      var current = DateTime(2026, 12, 5, 12);
      final service = EpisodeLabelService.inMemory(
        now: () => current,
        resolveCacheFile: () async => cacheFile,
        fetchEpisodes: (_) async => [_chapter(1, '旧标题', '2026-12-05')],
      );
      final labels = await service.loadWithEpisodeIndex(1);
      await service.flushForTesting();
      final persisted = await cacheFile.readAsString();
      current = DateTime(2026, 12, 15, 12);
      var offline = true;
      var requests = 0;
      final restored = EpisodeLabelService.inMemory(
        now: () => current,
        resolveCacheFile: () async => cacheFile,
        fetchEpisodes: (_) async {
          requests++;
          if (offline) throw StateError('offline');
          return [_chapter(2, '新标题', '2026-12-15')];
        },
      );
      await restored.ensureLoaded();

      expect(restored.cachedLabels([1]), {1: labels});
      expect(restored.fallbackLabelFor(1), '第 1 话 · 旧标题');
      expect(restored.episodeIndexesToRefresh([1]), {1});
      expect(await restored.loadWithEpisodeIndex(1), isNull);
      expect(restored.cachedLabels([1]), {1: labels});
      expect(restored.fallbackLabelFor(1), '第 1 话 · 旧标题');
      expect(restored.episodeIndexesToRefresh([1]), {1});
      await restored.flushForTesting();
      expect(await cacheFile.readAsString(), persisted);

      offline = false;
      expect(await restored.loadWithEpisodeIndex(1), {
        '2026-12-15': '第 2 话 · 新标题',
      });
      expect(requests, 2);
      expect(restored.episodeIndexesToRefresh([1]), isEmpty);
      expect(restored.fallbackLabelFor(1), '第 2 话 · 新标题');
      await restored.flushForTesting();
    },
  );

  for (final offset in [const Duration(hours: 1), const Duration(days: 1)]) {
    test(
      'future disk timestamp $offset is ignored and fetched again',
      () async {
        final temp = await tempRoot.createTemp('episode-label-future-');
        final cacheFile = File('${temp.path}/episode_labels.json');
        await cacheFile.writeAsString(
          jsonEncode({
            'source': 'test',
            'entries': {
              '1': {
                'at': now.add(offset).millisecondsSinceEpoch,
                'labels': {'2026-12-05': '未来缓存'},
                'episodes': [
                  {'number': 1, 'airDate': '2026-12-05', 'label': '未来缓存'},
                ],
              },
            },
          }),
        );
        var requests = 0;
        final service = EpisodeLabelService.inMemory(
          now: () => now,
          resolveCacheFile: () async => cacheFile,
          fetchEpisodes: (_) async {
            requests++;
            return [_chapter(1, '有效标题', '2026-12-05')];
          },
        );
        await service.ensureLoaded();

        expect(service.cachedLabels([1]), isEmpty);
        expect(service.fallbackLabelFor(1), isNull);
        expect(service.episodeIndexesToRefresh([1]), {1});
        expect(await service.loadWithEpisodeIndex(1), {
          '2026-12-05': '第 1 话 · 有效标题',
        });
        expect(requests, 1);
        expect(service.episodeIndexesToRefresh([1]), isEmpty);
        await service.flushForTesting();
      },
    );
  }

  test(
    'successful empty episode index is cached distinctly from a legacy cache',
    () async {
      final temp = await tempRoot.createTemp('episode-label-empty-');
      final cacheFile = File('${temp.path}/episode_labels.json');
      var requests = 0;
      final service = EpisodeLabelService.inMemory(
        now: () => now,
        resolveCacheFile: () async => cacheFile,
        fetchEpisodes: (_) async {
          requests++;
          return [];
        },
      );
      try {
        await service.loadWithEpisodeIndex(2);
        await service.loadWithEpisodeIndex(2);
        expect(requests, 1);
        expect(service.episodeIndexesToRefresh([2]), isEmpty);
        await service.flushForTesting();

        final restored = EpisodeLabelService.inMemory(
          now: () => now,
          resolveCacheFile: () async => cacheFile,
          fetchEpisodes: (_) async {
            requests++;
            return [];
          },
        );
        await restored.ensureLoaded();
        expect(restored.episodeIndexesToRefresh([2]), isEmpty);
        await restored.loadWithEpisodeIndex(2);
        expect(requests, 1);
      } finally {
        await service.flushForTesting();
        await temp.delete(recursive: true);
      }
    },
  );
}
