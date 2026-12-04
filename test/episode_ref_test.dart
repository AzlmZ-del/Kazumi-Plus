import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/player/controller/player_models.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/pages/history/history_controller.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:logger/logger.dart';
import 'package:kazumi/pages/video/video_controller.dart';

void main() {
  test(
    'offline entry selects a negative task slot without changing its episode',
    () {
      Logger.level = Level.off;
      final first = _episode(1, '第一季 第01话', 0);
      final second = _episode(1, '第二季 第01话', 0)
        ..storageSlot = -1
        ..episodePageUrl = '/season-2/1';
      final controller = VideoPageController(
        _History(),
        _Downloads(),
        _DownloadManager(),
      );
      controller.applyPlaybackArgs(
        OfflineVideoPlaybackArgs(
          bangumiItem: BangumiItem(
            id: 123,
            type: 2,
            name: 'Anime',
            nameCn: '番剧',
            summary: '',
            airDate: '',
            airWeekday: 0,
            rank: 0,
            images: {},
            tags: [],
            alias: [],
            ratingScore: 0,
            votes: 0,
            votesCount: [],
            info: '',
          ),
          pluginName: 'source',
          episodeNumber: 1,
          taskNumber: -1,
          road: 0,
          downloadedEpisodes: [first, second],
        ),
      );
      final resolved = controller.resolveEpisode(controller.selectedEpisode)!;
      expect(resolved.taskNumber, -1);
      expect(resolved.displayTitle, '第二季 第01话');
      expect(resolved.pageUrl, '/season-2/1');
      expect(resolved.historyEpisodeNumber, 1);
      expect(resolved.danmakuEpisodeNumber, 1);
      expect(controller.commentsEpisode, 1);
      expect(controller.currentHistoryIdentity!.episodePageUrl, '/season-2/1');
    },
  );
  group('EpisodeRef', () {
    test(
      'online keeps list index for history and parses title for danmaku',
      () {
        final episode = EpisodeRef.online(
          listIndex: 1,
          roadIndex: 0,
          displayTitle: '第13话',
          pageUrl: '/episode/13',
        );

        expect(episode.historyEpisodeNumber, 1);
        expect(episode.danmakuEpisodeNumber, 13);
        expect(episode.sortNumber, 13);
        expect(episode.originalRoadIndex, 0);
        expect(episode.pageUrl, '/episode/13');
      },
    );

    test(
      'online falls back to list index when title has no episode number',
      () {
        final episode = EpisodeRef.online(
          listIndex: 2,
          roadIndex: 1,
          displayTitle: 'OVA',
          pageUrl: '/ova',
        );

        expect(episode.historyEpisodeNumber, 2);
        expect(episode.danmakuEpisodeNumber, 2);
        expect(episode.sortNumber, isNull);
        expect(episode.originalRoadIndex, 1);
      },
    );

    test('offline uses downloaded episode number for history and danmaku', () {
      const episode = EpisodeRef.offline(
        listIndex: 1,
        roadIndex: 0,
        displayTitle: '第13话',
        pageUrl: '/episode/13',
        episodeNumber: 13,
        taskNumber: 21,
        originalRoadIndex: 2,
      );

      expect(episode.historyEpisodeNumber, 13);
      expect(episode.danmakuEpisodeNumber, 13);
      expect(episode.sortNumber, 13);
      expect(episode.originalRoadIndex, 2);
      expect(episode.taskNumber, 21);
      expect(episode.listIndex, 1);
      expect(episode.pageUrl, '/episode/13');
    });
  });

  test('PlaybackInitParams carries danmaku episode independently', () {
    const params = PlaybackInitParams(
      videoUrl: 'file:///tmp/video.mp4',
      offset: 0,
      isLocalPlayback: true,
      bangumiId: 1,
      pluginName: 'plugin',
      episode: 1,
      danmakuEpisodeNumber: 13,
      httpHeaders: {},
      adBlockerEnabled: false,
      episodeTitle: '第13话',
      referer: '',
      currentRoad: 0,
    );

    expect(params.episode, 1);
    expect(params.danmakuEpisodeNumber, 13);
  });

  group('OfflineRoadListSnapshot', () {
    test('preserves task slots for duplicate episode numbers', () {
      final first = _episode(1, '第一话', 0);
      final second = _episode(1, '第一话（另一来源）', 0)..storageSlot = 5;

      final snapshot = buildOfflineRoadListSnapshot([first, second]);

      expect(snapshot.roads.single.data, ['1', '5']);
      expect(snapshot.roads.single.identifier, ['第一话', '第一话（另一来源）']);
      expect(snapshot.episodesByTaskNumber[1], same(first));
      expect(snapshot.episodesByTaskNumber[5], same(second));
    });

    test('groups downloaded episodes by original road', () {
      final snapshot = buildOfflineRoadListSnapshot([
        _episode(2, '第二话', 2),
        _episode(1, '第一话', 0),
        _episode(4, '第四话', 2),
        _episode(3, '第三话', 0),
      ]);

      expect(snapshot.roads.length, 2);
      expect(snapshot.roads[0].name, '播放列表1');
      expect(snapshot.roads[0].data, ['1', '3']);
      expect(snapshot.roads[0].identifier, ['第一话', '第三话']);
      expect(snapshot.roads[1].name, '播放列表3');
      expect(snapshot.roads[1].data, ['2', '4']);
      expect(snapshot.displayRoadToOriginalRoad, {0: 0, 1: 2});
      expect(snapshot.originalRoadToDisplayRoad, {0: 0, 2: 1});
    });
  });
}

class _History implements HistoryController {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Downloads implements IDownloadRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DownloadManager implements IDownloadManager {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DownloadEpisode _episode(int episodeNumber, String name, int road) {
  return DownloadEpisode(
    episodeNumber,
    name,
    road,
    DownloadStatus.completed,
    1.0,
    0,
    0,
    '',
    '',
    '',
    DateTime(2026),
    '',
    0,
    '/episode/$episodeNumber',
  );
}
