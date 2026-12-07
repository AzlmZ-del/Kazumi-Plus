import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/modules/history/history_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/player/history_playback_service.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:kazumi/services/storage/storage.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _Repository implements IDownloadRepository {
  final records = <String, DownloadRecord>{};
  @override
  List<DownloadRecord> getAllRecords() => records.values.toList();
  @override
  DownloadRecord? getRecord(String key) => records[key];
  @override
  Future<void> putRecord(DownloadRecord record) async {
    records[record.key] = record;
  }

  @override
  Future<void> updateEpisode(
    String key,
    int slot,
    DownloadEpisode episode,
  ) async {
    records[key]!.episodes[slot] = episode;
  }

  @override
  DownloadRecord? getRecordByBangumiId(int bangumiId, String pluginName) =>
      records['${pluginName}_$bangumiId'];

  @override
  DownloadEpisode? getEpisode(
    int bangumiId,
    String pluginName,
    int episodeNumber,
  ) => getRecordByBangumiId(bangumiId, pluginName)?.episodes[episodeNumber];

  @override
  List<DownloadEpisode> getCompletedEpisodes(
    int bangumiId,
    String pluginName,
  ) =>
      getRecordByBangumiId(bangumiId, pluginName)?.episodes.values
          .where((episode) => episode.status == DownloadStatus.completed)
          .toList() ??
      [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Manager implements IDownloadManager {
  @override
  String? getLocalVideoPath(DownloadEpisode? episode) =>
      episode == null ? null : '/cache/${episode.taskNumber}.m3u8';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform originalPaths;

  setUpAll(() async {
    Logger.level = Level.off;
    originalPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('kazumi-download-identity-');
    PathProviderPlatform.instance = _Paths(root.path);
    Hive.init(root.path);
    await GStorage.init();
  });

  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    await root.delete(recursive: true);
  });

  setUp(() => Logger.level = Level.off);

  test(
    'concurrent additions preserve seasons, names and URL deduplication',
    () async {
      final repository = _Repository();
      final controller = DownloadController(
        repository,
        _Manager(),
        PluginsController(),
      );
      Future<void> add(
        String url,
        int number,
        String title, {
        String source = 'source',
      }) => controller.startDownload(
        bangumiId: 10639,
        bangumiName: 'Fate/Zero',
        bangumiCover: '',
        pluginName: source,
        episodeNumber: number,
        episodeName: title,
        road: 0,
        episodePageUrl: url,
      );
      // No rules are installed, so resolution fails without making network calls.
      await Future.wait([
        add('/season-1/1', 1, '第01集'),
        add('/season-2/1', 1, '第01集'),
        add('/season-1/2', 2, '第01集'),
        add('/season-1/1', 1, '第01集'),
        add('/another/1', 1, '第01集', source: 'other'),
      ]);
      final episodes = repository
          .getAllRecords()
          .expand((r) => r.episodes.values)
          .toList();
      expect(episodes.length, 4);
      expect(
        episodes.map((e) => e.downloadFileStem.toLowerCase()).toSet().length,
        4,
      );
      final record = repository.getRecord('source_10639')!;
      expect(record.episodes.length, 3);
      for (final entry in record.episodes.entries) {
        expect(entry.value.taskNumber, entry.key);
      }
      expect(episodes.first.downloadFileStem, '第01集');
    },
  );

  test('repository matches legacy URL without trailing slash', () async {
    DownloadEpisode episode(String url, int number) => DownloadEpisode(
      number,
      '第0$number集',
      0,
      DownloadStatus.completed,
      1,
      1,
      1,
      '',
      '',
      '',
      DateTime(2026),
      '',
      0,
      url,
    );
    final legacy = DownloadRecord(424242, 'Legacy', '', 'source', {
      1: episode('https://example.com/play/1', 1),
    }, DateTime(2026));
    final slashed = DownloadRecord(424243, 'Legacy Slash', '', 'source', {
      1: episode('https://example.com/play/1/', 1),
    }, DateTime(2026));
    final repository = DownloadRepository();
    await repository.putRecord(legacy);
    await repository.putRecord(slashed);
    try {
      // Old records stored the URL without the trailing slash; matching must
      // still resolve it for the slash-preserving normalized URL, and vice versa.
      expect(
        repository.getEpisodeByUrl(
          424242,
          'source',
          'https://example.com/play/1/',
        ),
        isNotNull,
      );
      expect(
        repository.getEpisodeByUrl(
          424243,
          'source',
          'https://example.com/play/1',
        ),
        isNotNull,
      );
    } finally {
      await repository.deleteRecord(legacy.key);
      await repository.deleteRecord(slashed.key);
    }
  });

  test('duplicate detection ignores trailing slash differences', () async {
    final repository = _Repository();
    repository.records['source_10639'] =
        DownloadRecord(10639, 'Fate/Zero', '', 'source', {
          1: DownloadEpisode(
            1,
            '第01集',
            0,
            DownloadStatus.completed,
            1,
            1,
            1,
            '',
            '',
            '',
            DateTime(2026),
            '',
            0,
            '/season-1/1',
          ),
        }, DateTime(2026));
    final controller = DownloadController(
      repository,
      _Manager(),
      PluginsController(),
    );
    Future<void> add(String url, int number) => controller.startDownload(
      bangumiId: 10639,
      bangumiName: 'Fate/Zero',
      bangumiCover: '',
      pluginName: 'source',
      episodeNumber: number,
      episodeName: '第0$number集',
      road: 0,
      episodePageUrl: url,
    );

    // Old record has no slash while the new normalized URL keeps it.
    await add('/season-1/1/', 1);
    expect(repository.records['source_10639']!.episodes, hasLength(1));

    // and the opposite direction.
    repository.records['source_10639']!.episodes[2] = DownloadEpisode(
      2,
      '第02集',
      0,
      DownloadStatus.completed,
      1,
      1,
      1,
      '',
      '',
      '',
      DateTime(2026),
      '',
      0,
      '/season-1/2/',
    );
    await add('/season-1/2', 2);
    expect(repository.records['source_10639']!.episodes, hasLength(2));
    expect(
      repository.records['source_10639']!.episodes[2]!.episodePageUrl,
      '/season-1/2/',
    );
  });

  test(
    'offline history matches a legacy URL despite its trailing slash',
    () async {
      final item = BangumiItem(
        id: 987654,
        type: 2,
        name: 'Anime',
        nameCn: 'Anime',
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
      );
      final downloads = _Repository()
        ..records['source_${item.id}'] =
            DownloadRecord(item.id, item.name, '', 'source', {
              2: DownloadEpisode(
                2,
                'Second episode',
                0,
                DownloadStatus.completed,
                1,
                1,
                1,
                '',
                '',
                '',
                DateTime(2026),
                '',
                0,
                'https://example.com/play/2',
                storageSlot: 2,
              ),
            }, DateTime(2026));
      final controller = DownloadController(
        downloads,
        _Manager(),
        PluginsController(),
      );
      final service = HistoryPlaybackService(PluginsController(), controller);
      final history = History(
        item,
        1,
        'source',
        DateTime(2026),
        '',
        'First episode',
        entryKind: HistoryEntryKind.offline,
        episodePageUrl: 'https://example.com/play/2/',
      );

      final result = await service.open(history);

      expect(result, isA<HistoryPlaybackReady>());
      final args =
          (result as HistoryPlaybackReady).args as OfflineVideoPlaybackArgs;
      expect(args.episodeNumber, 2);
      expect(args.taskNumber, 2);
      expect(args.road, 0);
    },
  );

  test(
    'sanitized and case-insensitive names cannot overwrite another episode',
    () async {
      final repository = _Repository();
      final controller = DownloadController(
        repository,
        _Manager(),
        PluginsController(),
      );
      for (final entry in ['A/B', 'A:B', 'a_b'].indexed) {
        await controller.startDownload(
          bangumiId: 1,
          bangumiName: 'Anime',
          bangumiCover: '',
          pluginName: 'source',
          episodeNumber: entry.$1 + 1,
          episodeName: entry.$2,
          road: 0,
          episodePageUrl: '/${entry.$1}',
        );
      }
      final episodes = repository.getAllRecords().single.episodes.values;
      expect(
        episodes.map((e) => e.downloadFileStem.toLowerCase()).toSet().length,
        3,
      );
    },
  );
}
