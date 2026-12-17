import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Repository implements IDownloadRepository {
  final Map<String, DownloadRecord> records = {};
  @override
  List<DownloadRecord> getAllRecords() => records.values.toList();
  @override
  DownloadRecord? getRecord(String key) => records[key];
  @override
  Future<void> putRecord(DownloadRecord record) async =>
      records[record.key] = record;
  @override
  Future<void> updateEpisode(
    String key,
    int slot,
    DownloadEpisode episode,
  ) async {
    records[key]!.episodes[slot] = episode;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Manager implements IDownloadManager {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late PathProviderPlatform originalPaths;
  setUpAll(() async {
    Logger.level = Level.off;
    temp = await Directory.systemTemp.createTemp('kazumi-add-episodes-');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(temp.path);
    Hive.init(temp.path);
    await GStorage.init();
  });
  tearDownAll(() async {
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    await temp.delete(recursive: true);
  });

  test(
    'adding new season episodes avoids duplicate URL and preserves slots',
    () async {
      final repository = _Repository();
      final controller = DownloadController(
        repository,
        _Manager(),
        PluginsController(),
      );
      final existing = DownloadEpisode(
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
        '/season1/episode1',
        downloadFileStem: '01',
      );
      repository.records['source_1'] = DownloadRecord(
        1,
        'Anime',
        '',
        'source',
        {1: existing},
        DateTime(2026),
      );

      const playVariables = <String, Object?>{'contentKey': 203787};
      Future<void> add(String url, int number) => controller.startDownload(
        bangumiId: 1,
        bangumiName: 'Anime',
        bangumiCover: '',
        pluginName: 'source',
        episodeNumber: number,
        episodeName: '第${number.toString().padLeft(2, '0')}集',
        road: 1,
        episodePageUrl: url,
        playVariables: playVariables,
      );
      await add('/season1/episode1', 1);
      await add('/season2/episode1', 1);
      final record = repository.getRecord('source_1')!;
      expect(record.episodes.length, 2);
      expect(
        record.episodes.values.map((episode) => episode.episodePageUrl).toSet(),
        {'/season1/episode1', '/season2/episode1'},
      );
      expect(
        record.episodes.values.map((episode) => episode.taskNumber).toSet(),
        {1, 2},
      );
      expect(record.episodes[2]!.playVariables, playVariables);
    },
  );
}
