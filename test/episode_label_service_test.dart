import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/bangumi/episode_item.dart';
import 'package:kazumi/services/anime_schedule/episode_label_service.dart';

void main() {
  group('EpisodeLabelsStore', () {
    for (final missingOnly in [false, true]) {
      final method = missingOnly ? 'loadMissing' : 'loadAll';
      Future<void> load(EpisodeLabelsStore store, Iterable<int> ids) =>
          missingOnly ? store.loadMissing(ids) : store.loadAll(ids);

      testWidgets('$method supports timeout on an empty request', (
        tester,
      ) async {
        final store = EpisodeLabelsStore(
          loader: (_) async => throw StateError('must not load'),
        );
        var timedOut = false;

        final pending = load(store, []).timeout(
          const Duration(seconds: 8),
          onTimeout: () {
            timedOut = true;
          },
        );
        await tester.pump();
        await pending;

        expect(timedOut, isFalse);
        expect(store.labels, isEmpty);
      });

      testWidgets('$method completes before timeout with labels', (
        tester,
      ) async {
        final response = Completer<Map<String, String>?>();
        final store = EpisodeLabelsStore(loader: (_) => response.future);
        var timedOut = false;
        final pending = load(store, [1]).timeout(
          const Duration(seconds: 8),
          onTimeout: () {
            timedOut = true;
          },
        );

        response.complete({'2026-11-18': '第 1 话'});
        await tester.pump();
        await pending;

        expect(timedOut, isFalse);
        expect(store.labels[1], {'2026-11-18': '第 1 话'});
      });

      testWidgets('$method times out and still accepts late labels', (
        tester,
      ) async {
        final response = Completer<Map<String, String>?>();
        final store = EpisodeLabelsStore(loader: (_) => response.future);
        var timedOut = false;
        final pending = load(store, [1]).timeout(
          const Duration(seconds: 8),
          onTimeout: () {
            timedOut = true;
          },
        );

        await tester.pump(const Duration(seconds: 7));
        expect(timedOut, isFalse);
        await tester.pump(const Duration(seconds: 1));
        await pending;
        expect(timedOut, isTrue);
        expect(store.labels, isEmpty);

        response.complete({'2026-11-18': '第 1 话'});
        await tester.pump();
        expect(store.labels[1], {'2026-11-18': '第 1 话'});
      });

      testWidgets('$method propagates loader errors through timeout', (
        tester,
      ) async {
        final response = Completer<Map<String, String>?>();
        final store = EpisodeLabelsStore(loader: (_) => response.future);
        final error = StateError('offline');
        var timedOut = false;
        final pending = load(store, [1]).timeout(
          const Duration(seconds: 8),
          onTimeout: () {
            timedOut = true;
          },
        );
        final assertion = expectLater(pending, throwsA(same(error)));

        response.completeError(error);
        await tester.pump();
        await assertion;
        expect(timedOut, isFalse);
        expect(store.labels, isEmpty);
      });
    }

    test('加载完成后把返回值写进 labels（回归：只刷新不写值）', () async {
      var changes = 0;
      final store = EpisodeLabelsStore(
        loader: (id) async => {'2026-11-18': '第 7 话 · 潜入黑暗斗技场'},
        onChanged: () => changes++,
      );

      await store.loadAll([646154]);

      // This assertion is the bug that shipped to a real device: the request went out but the result never reached the state.
      expect(store.labels[646154], isNotNull);
      expect(store.labels[646154]!['2026-11-18'], '第 7 话 · 潜入黑暗斗技场');
      expect(changes, 1);
    });

    test('并发加载多个条目，全部写入', () async {
      final responses = <int, Completer<Map<String, String>?>>{};
      final store = EpisodeLabelsStore(
        loader: (id) => (responses[id] = Completer()).future,
      );

      final pending = store.loadAll([1, 2, 3, 4]);
      expect(responses.keys, [1, 2, 3, 4]);
      for (final entry in responses.entries) {
        entry.value.complete({'2026-11-18': '第 ${entry.key} 话'});
      }
      await pending;

      expect(store.labels.keys, containsAll([1, 2, 3, 4]));
    });

    test('失败（null）不写入，允许下次重试', () async {
      var attempt = 0;
      final store = EpisodeLabelsStore(
        loader: (id) async {
          attempt++;
          return attempt == 1 ? null : {'2026-11-18': '第 1 话'};
        },
      );

      await store.loadAll([9]);
      expect(store.labels.containsKey(9), isFalse, reason: '失败不该被记成已加载');

      await store.loadAll([9]);
      expect(store.labels[9], isNotNull, reason: '应能重试成功');
      expect(attempt, 2);
    });

    test('抛异常时不卡住后续，且不影响其它条目', () async {
      final store = EpisodeLabelsStore(
        loader: (id) async {
          if (id == 1) throw StateError('boom');
          return {'2026-11-18': '第 $id 话'};
        },
      );

      await expectLater(store.loadAll([1]), throwsA(isA<StateError>()));
      // The throwing entry can be retried.
      await store.loadAll([2]);
      expect(store.labels[2], isNotNull);
    });

    test('同一条目只合并在途加载，不永久跳过', () async {
      var calls = 0;
      final response = Completer<Map<String, String>>();
      final store = EpisodeLabelsStore(
        loader: (id) {
          calls++;
          return response.future;
        },
      );

      final first = store.loadAll([1, 1]);
      var secondCompleted = false;
      final second = store.loadAll([1]).then((_) => secondCompleted = true);
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      expect(secondCompleted, isFalse);
      response.complete({'2026-11-18': '第 1 话'});
      await Future.wait([first, second]);
      expect(secondCompleted, isTrue);
      await store.loadAll([1]);
      expect(calls, 2);
    });

    test('merge 只并缓存，不触发网络', () async {
      var calls = 0;
      final store = EpisodeLabelsStore(
        loader: (id) async {
          calls++;
          return null;
        },
      );

      store.merge({
        1: {'2026-11-18': '第 1 话 · 缓存'},
      });

      expect(store.labels[1]!['2026-11-18'], '第 1 话 · 缓存');
      expect(calls, 0);
    });

    test(
      'loadMissing skips cached and empty entries, fetching only missing IDs',
      () async {
        final calls = <int>[];
        final store = EpisodeLabelsStore(
          loader: (id) async {
            calls.add(id);
            return {'2026-11-18': '第 $id 话'};
          },
        );
        store.merge({
          1: {'2026-11-18': '缓存'},
          2: {},
        });

        await store.loadMissing([1, 2, 3]);

        expect(calls, [3]);
        expect(store.labels[1], {'2026-11-18': '缓存'});
        expect(store.labels[2], isEmpty);
        expect(store.labels[3], {'2026-11-18': '第 3 话'});
      },
    );

    test(
      'loadMissing joins an indexed refresh even when cached labels exist',
      () async {
        var calls = 0;
        final response = Completer<Map<String, String>?>();
        final store = EpisodeLabelsStore(
          loader: (id) {
            calls++;
            return response.future;
          },
        );
        store.merge({
          1: {'2026-11-18': '旧标题'},
        });

        final first = store.loadAll([1]);
        var secondCompleted = false;
        final second = store
            .loadMissing([1])
            .then((_) => secondCompleted = true);
        await Future<void>.delayed(Duration.zero);

        expect(calls, 1);
        expect(secondCompleted, isFalse);
        response.complete({'2026-11-18': '新标题'});
        await Future.wait([first, second]);

        expect(secondCompleted, isTrue);
        expect(store.labels[1], {'2026-11-18': '新标题'});
      },
    );

    test(
      'loadMissing waits for an in-flight refresh despite cached labels',
      () async {
        final response = Completer<Map<String, String>?>();
        final store = EpisodeLabelsStore(loader: (_) => response.future);
        store.merge({
          1: {'2026-11-18': '旧标题'},
        });
        final refreshing = store.loadAll([1]);
        var joined = false;
        final waiter = store.loadMissing([1]).then((_) => joined = true);
        await Future<void>.delayed(Duration.zero);

        expect(joined, isFalse);
        response.complete({'2026-11-18': '新标题'});
        await Future.wait([refreshing, waiter]);

        expect(joined, isTrue);
        expect(store.labels[1], {'2026-11-18': '新标题'});
      },
    );

    test(
      'loadMissing does not retry cached successful empty results',
      () async {
        var calls = 0;
        final store = EpisodeLabelsStore(
          loader: (id) async {
            calls++;
            return <String, String>{};
          },
        );
        store.merge({1: {}});

        await store.loadMissing([1]);
        expect(calls, 0);
        expect(store.labels[1], isEmpty);
      },
    );

    test('failed same-ID request can be retried', () async {
      var calls = 0;
      final store = EpisodeLabelsStore(
        loader: (id) async {
          if (calls++ == 0) throw StateError('offline');
          return {'2026-11-18': '恢复后的标题'};
        },
      );

      await expectLater(store.loadMissing([1]), throwsA(isA<StateError>()));
      await store.loadMissing([1]);

      expect(calls, 2);
      expect(store.labels[1], {'2026-11-18': '恢复后的标题'});
    });
  });

  group('页面复查与服务层自然日缓存', () {
    test('同一本地自然日不联网，午夜后换成新文案', () async {
      final cache = _CacheFixture();
      cache.episodes = [_episode('旧标题')];
      await cache.store.loadAll([1]);
      expect(cache.store.labels[1], {'2026-11-18': '第 1 话 · 旧标题'});

      cache.episodes = [_episode('新标题')];
      cache.advance(const Duration(hours: 23, minutes: 59));
      await cache.store.loadAll([1]);
      expect(cache.requests, 1);
      expect(cache.changes, 1);

      cache.advance(const Duration(minutes: 1));
      await cache.store.loadAll([1]);
      expect(cache.requests, 2);
      expect(cache.store.labels[1], {'2026-11-18': '第 1 话 · 新标题'});
    });

    test('空结果同日复用，次日能显示补录的章节', () async {
      final cache = _CacheFixture();
      await cache.store.loadAll([1]);
      expect(cache.store.labels[1], isEmpty);
      cache.episodes = [_episode('后来补录')];
      cache.advance(const Duration(hours: 12));
      await cache.store.loadAll([1]);
      expect(cache.requests, 1);
      expect(cache.store.labels[1], isEmpty);

      cache.advance(const Duration(hours: 12));
      await cache.store.loadAll([1]);
      expect(cache.requests, 2);
      expect(cache.store.labels[1], {'2026-11-18': '第 1 话 · 后来补录'});
    });

    test('次日刷新失败保留旧文案，同日可以重试', () async {
      final cache = _CacheFixture();
      cache.episodes = [_episode('旧标题')];
      await cache.store.loadAll([1]);
      cache.advance(const Duration(days: 1));
      cache.fail = true;
      await cache.store.loadAll([1]);
      expect(cache.store.labels[1], {'2026-11-18': '第 1 话 · 旧标题'});
      expect(cache.requests, 2);
      expect(cache.changes, 1);

      cache.fail = false;
      cache.episodes = [_episode('重试成功')];
      await cache.store.loadAll([1]);
      expect(cache.requests, 3);
      expect(cache.store.labels[1], {'2026-11-18': '第 1 话 · 重试成功'});
    });

    test('同日回拨时钟后未来时间缓存不算新鲜', () async {
      final cache = _CacheFixture();
      cache.advance(const Duration(hours: 12));
      cache.episodes = [_episode('回拨前')];
      await cache.store.loadAll([1]);
      cache.advance(const Duration(hours: -1));
      expect(cache._service.episodeIndexesToRefresh([1]), {1});
      cache.episodes = [_episode('回拨后')];
      await cache.store.loadAll([1]);

      expect(cache.requests, 2);
      expect(cache.store.labels[1], {'2026-11-18': '第 1 话 · 回拨后'});
      expect(cache._service.episodeIndexesToRefresh([1]), isEmpty);
    });
  });

  group('labelFor', () {
    const labels = {'2026-11-18': '第 7 话 · 秘密兵器を作ってみた！'};

    test('按 UTC 日优先命中', () {
      final airTime = DateTime(2026, 11, 18, 21).toUtc();
      expect(
        EpisodeLabelService.labelFor(labels, airTime),
        '第 7 话 · 秘密兵器を作ってみた！',
      );
    });

    test('UTC 日未命中时回退 +9 / +8 小时', () {
      final airTime = DateTime(2026, 11, 18, 1, 29).toUtc();
      expect(
        EpisodeLabelService.labelFor(const {
          '2026-11-19': '第 8 话 · 别的一天',
        }, airTime),
        isNull,
      );
      expect(
        EpisodeLabelService.labelFor(const {
          '2026-11-17': '第 21 话 · 龟裂',
        }, airTime),
        '第 21 话 · 龟裂',
      );
      expect(
        EpisodeLabelService.labelFor(labels, airTime),
        '第 7 话 · 秘密兵器を作ってみた！',
      );
    });

    test('没有文案或没有时刻时返回 null', () {
      expect(
        EpisodeLabelService.labelFor(null, DateTime(2026, 11, 18)),
        isNull,
      );
      expect(
        EpisodeLabelService.labelFor(const {}, DateTime(2026, 11, 18)),
        isNull,
      );
      expect(EpisodeLabelService.labelFor(labels, null), isNull);
    });
  });
}

EpisodeInfo _episode(String title) => EpisodeInfo(
  id: 1,
  episode: 1,
  type: 0,
  name: '',
  nameCn: title,
  airDate: '2026-11-18',
);

class _CacheFixture {
  DateTime _now = DateTime(2026, 11, 18);
  int requests = 0;
  int changes = 0;
  bool fail = false;
  List<EpisodeInfo> episodes = [];

  late final _service = EpisodeLabelService.inMemory(
    now: () => _now,
    fetchEpisodes: (_) async {
      requests++;
      if (fail) throw StateError('请求失败');
      return episodes;
    },
  );
  late final store = EpisodeLabelsStore(
    loader: _service.load,
    onChanged: () => changes++,
  );

  void advance(Duration duration) => _now = _now.add(duration);
}
