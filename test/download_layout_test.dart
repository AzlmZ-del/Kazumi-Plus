import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/request/core/dio_factory.dart';
import 'package:kazumi/services/download/download_manager.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

DownloadEpisode _episode(String title, {String stem = ''}) => DownloadEpisode(
  1,
  title,
  0,
  DownloadStatus.pending,
  0,
  0,
  0,
  '',
  '',
  '',
  null,
  '',
  0,
  '/episode/1',
  downloadFileStem: stem,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform originalPaths;
  late HttpOverrides? originalOverrides;
  late HttpServer server;
  late Level originalLogLevel;
  final payload = List<int>.generate(1024, (i) => i % 251);

  setUpAll(() async {
    originalLogLevel = Logger.level;
    Logger.level = Level.off;
    originalPaths = PathProviderPlatform.instance;
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    root = await Directory.systemTemp.createTemp('kazumi-layout-');
    PathProviderPlatform.instance = _Paths(root.path);
    Hive.init(root.path);
    await GStorage.init();
    DioFactory.reset();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path.endsWith('.m3u8')) {
        request.response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        request.response.write(
          '#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nsegment.ts\n#EXT-X-ENDLIST\n',
        );
      } else {
        request.response.headers.contentType = ContentType('video', 'mp4');
        request.response.add(payload);
      }
      await request.response.close();
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
    DioFactory.reset();
    await Hive.close();
    PathProviderPlatform.instance = originalPaths;
    HttpOverrides.global = originalOverrides;
    Logger.level = originalLogLevel;
    await root.delete(recursive: true);
  });

  Future<void> download(
    DownloadEpisode episode,
    String name,
    String media,
  ) async {
    final manager = DownloadManager();
    final done = Completer<void>();
    manager.onProgress = (_, _, current, _) {
      if (!done.isCompleted &&
          (current.status == DownloadStatus.completed ||
              current.status == DownloadStatus.failed)) {
        done.complete();
      }
    };
    await manager.enqueue(
      DownloadRequest(
        recordKey: 'test',
        bangumiId: 1,
        bangumiName: name,
        pluginName: 'source',
        episodeNumber: 1,
        m3u8Url: 'http://127.0.0.1:${server.port}/$media',
        httpHeaders: {},
        adBlockerEnabled: false,
        episode: episode,
      ),
    );
    await done.future.timeout(const Duration(seconds: 15));
    expect(
      episode.status,
      DownloadStatus.completed,
      reason: episode.errorMessage,
    );
  }

  test(
    'direct media uses Bangumi title root and persisted episode stem',
    () async {
      final episode = _episode('changed title', stem: '第01集');
      await download(episode, '番剧直链', 'video.mkv?token=test');
      expect(
        episode.localM3u8Path,
        path.join(root.path, 'downloads', '番剧直链', '第01集.mkv'),
      );
      expect(await File(episode.localM3u8Path).readAsBytes(), payload);
    },
  );

  test('HLS assets use persisted episode title folder', () async {
    final episode = _episode('changed title', stem: '第02集');
    await download(episode, '番剧切片', 'playlist.m3u8');
    final directory = path.join(root.path, 'downloads', '番剧切片', '第02集');
    expect(episode.downloadDirectory, directory);
    expect(episode.localM3u8Path, path.join(directory, 'playlist.m3u8'));
    expect(
      await File(path.join(directory, 'seg_00000.ts')).readAsBytes(),
      payload,
    );
    expect(
      await File(episode.localM3u8Path).readAsString(),
      contains('seg_00000.ts'),
    );
  });

  test(
    'deleting direct episode removes temp validator and cache only for that episode',
    () async {
      final directory = await root.createTemp('direct-delete-');
      final episode = _episode('第一集', stem: '第一集')
        ..downloadDirectory = directory.path
        ..localM3u8Path = path.join(directory.path, '第一集.mp4');
      final own = [
        episode.localM3u8Path,
        '${episode.localM3u8Path}.tmp',
        '${episode.localM3u8Path}.tmp.etag',
        path.join(directory.path, '第一集.danmaku.json'),
      ];
      for (final file in own) {
        await File(file).writeAsString('data');
      }
      final other = File(path.join(directory.path, '第二集.mp4'));
      await other.writeAsString('keep');
      await DownloadManager().deleteEpisodeFiles(
        1,
        '番剧',
        'source',
        1,
        episode: episode,
      );
      for (final file in own) {
        expect(await File(file).exists(), isFalse);
      }
      expect(await other.readAsString(), 'keep');
    },
  );

  test('deleting HLS episode leaves sibling media intact', () async {
    final directory = await root.createTemp('hls-delete-');
    final media = await Directory(path.join(directory.path, '第一集')).create();
    await File(path.join(media.path, 'seg_00000.ts')).writeAsString('segment');
    final other = File(path.join(directory.path, '第二集.mp4'));
    await other.writeAsString('keep');
    final episode = _episode('第一集', stem: '第一集')
      ..downloadDirectory = media.path
      ..localM3u8Path = path.join(media.path, 'playlist.m3u8');
    await DownloadManager().deleteEpisodeFiles(
      1,
      '番剧',
      'source',
      1,
      episode: episode,
    );
    expect(await media.exists(), isFalse);
    expect(await other.readAsString(), 'keep');
  });

  test('legacy episode deletion keeps other numbered directories', () async {
    final directory = await root.createTemp('legacy-delete-');
    final media = await Directory(path.join(directory.path, '1')).create();
    await File(path.join(media.path, 'video.mp4.tmp')).writeAsString('partial');
    final other = await Directory(path.join(directory.path, '2')).create();
    final episode = _episode('first')..downloadDirectory = media.path;
    await DownloadManager().deleteEpisodeFiles(
      1,
      '番剧',
      'source',
      1,
      episode: episode,
    );
    expect(await media.exists(), isFalse);
    expect(await other.exists(), isTrue);
  });

  test('Windows device-name prefixes are sanitized', () {
    for (final name in ['CON.txt', 'AUX - title', 'LPT1.extra', 'NUL']) {
      expect(downloadBangumiDirectoryName(name), 'video');
    }
  });
}
