import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/repositories/download_repository.dart';
import 'package:kazumi/services/download/download_manager.dart';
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Manager implements IDownloadManager {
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
