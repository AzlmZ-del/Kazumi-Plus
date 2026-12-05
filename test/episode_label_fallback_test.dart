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

  test('known AniList episode matches only the indexed main episode', () async {
    final service = EpisodeLabelService.inMemory(
      now: () => now,
      fetchEpisodes: (_) async => [
        _chapter(11, '同集特别篇', '2026-12-05', type: 1),
        _chapter(11, '对应正片', ''),
        _chapter(12, '另一集', '2026-12-05'),
      ],
    );

    final dateLabels = await service.loadWithEpisodeIndex(1);

    expect(dateLabels!['2026-12-05'], contains('同集特别篇'));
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
            '7': {
              'at': now.millisecondsSinceEpoch,
              'labels': {'2026-12-05': '旧版日期标题'},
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

  test('index refresh includes uncached, legacy and expired IDs', () async {
    var current = now;
    final service = EpisodeLabelService.inMemory(
      now: () => current,
      fetchEpisodes: (id) async =>
          id == 2 ? [] : [_chapter(1, '标题', '2026-12-05')],
    );
    service.debugLoadLegacyCache(1, now, const {'2026-12-05': '旧缓存'});

    expect(service.episodeIndexesToRefresh([1, 2, 3]), {1, 2, 3});
    await service.loadWithEpisodeIndex(2);
    await service.loadWithEpisodeIndex(3);
    expect(service.episodeIndexesToRefresh([1, 2, 3]), {1});

    current = now.add(const Duration(minutes: 31));
    expect(service.episodeIndexesToRefresh([1, 2, 3]), {1, 2, 3});
  });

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
